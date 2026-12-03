/// - **Overlay**: higher-order — Typed GraphQL client (Effect `GraphQLClient`, `GraphQLGroup`, `GraphQLMiddleware`): Schema-encoded variables, strict and partial result decoding, subscriptions with retry, cursor pagination, middlewares and test clients.

// ---------------------------------------------------------------------------
// Middleware

///|
/// Wraps the requests of the operations it is attached to (Effect
/// `GraphQLMiddleware`). `next` sends the request on; errors raised by a
/// middleware other than `GraphQLClientError` become defects.
pub struct GraphQLMiddleware {
  priv execute_fn : async (
    AnyOperation,
    GraphQLRequest,
    async (GraphQLRequest) -> ExecutionResult,
  ) -> ExecutionResult
  priv subscribe_fn : (
    AnyOperation,
    GraphQLRequest,
    (GraphQLRequest) -> @Stream.Stream[ExecutionResult, GraphQLClientError],
  ) -> @Stream.Stream[ExecutionResult, GraphQLClientError]
}

///|
/// A middleware from its request and subscription wrappers.
pub fn GraphQLMiddleware::make(
  execute~ : async (
    AnyOperation,
    GraphQLRequest,
    async (GraphQLRequest) -> ExecutionResult,
  ) -> ExecutionResult,
  subscribe~ : (
    AnyOperation,
    GraphQLRequest,
    (GraphQLRequest) -> @Stream.Stream[ExecutionResult, GraphQLClientError],
  ) -> @Stream.Stream[ExecutionResult, GraphQLClientError],
) -> GraphQLMiddleware {
  { execute_fn: execute, subscribe_fn: subscribe, }
}

///|
fn defect(message : String) -> @Concurrent.Defect {
  { message, location: "GraphQLClient", }
}

///|
fn[A] client_outcome(err : Error) -> @Concurrent.Outcome[A, GraphQLClientError] {
  match err {
    GraphQLClientError(..) as e => Failure(e)
    _ => Defect(defect(error_message(err)))
  }
}

///|
/// A middleware that rewrites each request (Effect
/// `GraphQLMiddleware.mapRequest`), e.g. to add an authorization header.
pub fn GraphQLMiddleware::map_request(
  f : async (GraphQLRequest, AnyOperation) -> GraphQLRequest,
) -> GraphQLMiddleware {
  {
    execute_fn: (operation, request, next) => next(f(request, operation)),
    subscribe_fn: (operation, request, next) => {
      @Stream.Stream::unwrap(() => {
        Success(next(f(request, operation))) catch {
          err => client_outcome(err)
        }
      })
    },
  }
}

// ---------------------------------------------------------------------------
// Group

///|
/// A set of operations with uniquely named members and shared middlewares
/// (Effect `GraphQLGroup`).
pub struct GraphQLGroup {
  operations : Array[AnyOperation]
  middlewares : Array[GraphQLMiddleware]
  priv inherited : Map[String, Array[GraphQLMiddleware]]
}

///|
fn make_group(
  operations : ArrayView[(AnyOperation, Array[GraphQLMiddleware])],
  middlewares : Array[GraphQLMiddleware],
) -> GraphQLGroup raise Failure {
  let by_name : Map[String, AnyOperation] = Map([])
  let inherited : Map[String, Array[GraphQLMiddleware]] = Map([])
  let ops = []
  for entry in operations {
    let (op, inh) = entry
    match by_name.get(op.name) {
      Some(existing) =>
        if existing.document != op.document || existing.kind != op.kind {
          raise Failure("GraphQLGroup: duplicate operation name \"\{op.name}\"")
        }
      None => {
        by_name[op.name] = op
        inherited[op.name] = inh
        ops.push(op)
      }
    }
  }
  { operations: ops, middlewares, inherited, }
}

///|
/// A group of operations (Effect `GraphQLGroup.make`). Two different
/// operations with the same name fail.
pub fn GraphQLGroup::make(
  operations : ArrayView[AnyOperation],
) -> GraphQLGroup raise Failure {
  make_group(operations.iter().map(o => (o, [])).collect(), [])
}

///|
/// The group with `middleware` applied to all its operations.
pub fn GraphQLGroup::middleware(
  self : GraphQLGroup,
  middleware : GraphQLMiddleware,
) -> GraphQLGroup {
  { ..self, middlewares: [..self.middlewares, middleware], }
}

///|
/// One group of the operations of `groups`, each keeping its group's
/// middlewares (Effect `GraphQLGroup.merge`).
pub fn GraphQLGroup::merge(
  groups : ArrayView[GraphQLGroup],
) -> GraphQLGroup raise Failure {
  let entries = []
  for g in groups {
    for op in g.operations {
      let inh = g.inherited.get(op.name).unwrap_or([])
      entries.push((op, [..inh, ..g.middlewares]))
    }
  }
  make_group(entries, [])
}

///|
/// Whether the group has an operation named `name`.
pub fn GraphQLGroup::contains(self : GraphQLGroup, name : String) -> Bool {
  self.inherited.contains(name)
}

///|
fn GraphQLGroup::middlewares_for(
  self : GraphQLGroup,
  name : String,
) -> Array[GraphQLMiddleware] {
  [..self.inherited.get(name).unwrap_or([]), ..self.middlewares]
}

// ---------------------------------------------------------------------------
// Client

///|
/// The data of a response together with its errors (Effect
/// `PartialResult`); `result` is the whole response.
pub(all) struct PartialResult[R] {
  data : R
  errors : Array[GraphQLError]
  result : ExecutionResult
}

///|
/// Options given to test handlers.
pub(all) struct TestCallOptions {
  headers : Array[(String, String)]
  url_params : Array[(String, String)]
}

///|
priv struct TestHandler {
  execute : (async (Json, TestCallOptions) -> Json)?
  subscribe : ((Json, TestCallOptions) -> @Stream.Stream[
    Json,
    GraphQLClientError,
  ])?
}

///|
/// Handlers of a test client, by operation (Effect `TestHandlers`).
pub struct TestHandlers {
  priv handlers : Map[String, TestHandler]
}

///|
/// No handlers.
pub fn TestHandlers::new() -> TestHandlers {
  { handlers: Map([]), }
}

///|
fn schema_message(err : Error) -> String {
  match err {
    @Schema.SchemaError(issue) => "\{issue}"
    _ => error_message(err)
  }
}

///|
/// Handle the query or mutation `op` with `handler`.
pub fn[V, R] TestHandlers::on(
  self : TestHandlers,
  op : Operation[V, R],
  handler : async (V, TestCallOptions) -> @Concurrent.Outcome[
    R,
    GraphQLClientError,
  ],
) -> TestHandlers {
  let execute = async fn(vars : Json, options : TestCallOptions) -> Json {
    let v = op.variables.decode(vars)
    match handler(v, options) {
      Success(r) => op.result.encode(r)
      Failure(e) => raise e
      other =>
        raise Failure(
          "test handler of \{op.name} ended with \{@debug.to_string(other.cancel_reason())}",
        )
    }
  }
  self.handlers[op.name] = { execute: Some(execute), subscribe: None, }
  self
}

///|
/// Handle the subscription `op` with `handler`.
pub fn[V, R] TestHandlers::on_subscription(
  self : TestHandlers,
  op : Operation[V, R],
  handler : (V, TestCallOptions) -> @Stream.Stream[R, GraphQLClientError],
) -> TestHandlers {
  let subscribe = (vars : Json, options : TestCallOptions) => {
    let v = op.variables.decode(vars) catch {
      err =>
        return @Stream.Stream::fail(
          GraphQLClientError(
            operation=op.name,
            reason=EncodeError(schema_message(err)),
          ),
        )
    }
    handler(v, options).map_async(r => {
      Success(op.result.encode(r)) catch {
        err =>
          Failure(
            GraphQLClientError(
              operation=op.name,
              reason=DecodeError(schema_message(err)),
            ),
          )
      }
    })
  }
  self.handlers[op.name] = { execute: None, subscribe: Some(subscribe), }
  self
}

///|
priv enum Backend {
  Live(GraphQLProtocol)
  Test(TestHandlers)
}

///|
/// A GraphQL client (Effect `GraphQLClient`): runs typed operations over
/// a `GraphQLProtocol` (or test handlers), applying group and operation
/// middlewares.
pub struct GraphQLClient {
  priv backend : Backend
  priv group : GraphQLGroup?
  priv retry : @Schedule.StepSchedule[Int64, GraphQLClientError]
  priv clock : @Async.AsyncClock
}

///|
/// The default subscription retry (Effect `defaultSubscriptionRetry`):
/// exponential from 500 ms by 1.5, each delay capped at 5 s but at least the
/// error's `retry_after`. Only retryable errors are retried.
pub fn default_subscription_retry() -> @Schedule.StepSchedule[
  Int64,
  GraphQLClientError,
] {
  @Schedule.StepSchedule::exponential(
    @Concurrent.Duration::millis(500L),
    factor=1.5,
  ).modify_delay_with_metadata((input, delay, _) => {
    let capped = if delay > 5000L { 5000L } else { delay }
    match input.retry_after() {
      Some(d) => {
        let ms = d.to_millis().unwrap_or(0L)
        if ms > capped {
          ms
        } else {
          capped
        }
      }
      None => capped
    }
  })
}

///|
fn retryable_only(
  schedule : @Schedule.StepSchedule[Int64, GraphQLClientError],
) -> @Schedule.StepSchedule[Int64, GraphQLClientError] {
  @Schedule.StepSchedule::from_step(() => {
    let step = schedule.to_step()
    (now, input : GraphQLClientError) => {
      if input.is_retryable() {
        step(now, input)
      } else {
        Done(0L)
      }
    }
  })
}

///|
/// A client over `protocol` (Effect `GraphQLClient.make`). With
/// `group`, only its operations may be run and its middlewares apply.
/// `subscription_retry` (default `default_subscription_retry()`) is
/// applied to retryable subscription failures; `clock` dates
/// `retry-after` headers and paces retries.
pub fn GraphQLClient::make(
  protocol : GraphQLProtocol,
  group? : GraphQLGroup,
  subscription_retry~ : @Schedule.StepSchedule[Int64, GraphQLClientError] = default_subscription_retry(),
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> GraphQLClient {
  {
    backend: Live(protocol),
    group,
    retry: retryable_only(subscription_retry),
    clock,
  }
}

///|
/// A client answering from `handlers` (Effect `GraphQLClient.makeTest`).
/// Operations without a handler are defects ("Unimplemented operation").
/// Results go through the operation's Schemas, as over a transport.
pub fn GraphQLClient::make_test(
  handlers : TestHandlers,
  group? : GraphQLGroup,
) -> GraphQLClient {
  {
    backend: Test(handlers),
    group,
    retry: retryable_only(default_subscription_retry()),
    clock: @Async.AsyncClock::live(),
  }
}

///|
let graphql_client_tag : @Layer.ServiceTag[GraphQLClient] = @Layer.ServiceTag::new(
  "effect/graphql/GraphQLClient",
)

///|
/// The service tag of `GraphQLClient`.
pub fn GraphQLClient::tag() -> @Layer.ServiceTag[GraphQLClient] {
  graphql_client_tag
}

///|
/// A layer providing `client` under `GraphQLClient::tag()`.
pub fn[E] GraphQLClient::layer(client : GraphQLClient) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(graphql_client_tag, client)
}

///|
/// A layer providing a test client (Effect `GraphQLClient.layerTest`).
pub fn[E] GraphQLClient::layer_test(
  handlers : TestHandlers,
  group? : GraphQLGroup,
) -> @Layer.Layer[E] {
  GraphQLClient::layer(GraphQLClient::make_test(handlers, group?))
}

///|
fn client_error(
  op : String,
  reason : GraphQLClientErrorReason,
) -> GraphQLClientError {
  GraphQLClientError(operation=op, reason~)
}

///|
fn is_status_ok(result : ExecutionResult) -> Bool {
  match result.status {
    None => true
    Some(s) => s >= 200 && s < 300
  }
}

///|
/// The error of a response without usable data (Effect `failResponse`).
fn fail_response(
  op : String,
  result : ExecutionResult,
  now_ms : Int64,
) -> GraphQLClientError {
  if result.errors.length() > 0 {
    return client_error(
      op,
      ResponseError(ResponseError::of_result(result, now_ms~)),
    )
  }
  if is_status_ok(result) {
    return client_error(
      op,
      DecodeError("data is null or missing without errors"),
    )
  }
  let status = result.status.unwrap_or(0)
  client_error(
    op,
    TransportError(
      TransportError::make(
        "HTTP \{status} response without GraphQL errors",
        status?=result.status,
        headers=result.headers,
        retry_after?=parse_retry_after(
          header_of(result.headers, "retry-after"),
          now_ms,
        ),
      ),
    ),
  )
}

///|
fn has_data(result : ExecutionResult) -> Bool {
  match result.data {
    None | Some(Null) => false
    _ => true
  }
}

///|
fn[R] decode_data(
  op : String,
  schema : @Schema.Schema[R],
  data : Json,
) -> R raise GraphQLClientError {
  schema.decode(data) catch {
    err => raise client_error(op, DecodeError(schema_message(err)))
  }
}

///|
fn[V, R] Operation::decode_strict(
  self : Operation[V, R],
  result : ExecutionResult,
  now_ms : Int64,
) -> R raise GraphQLClientError {
  if !is_status_ok(result) || result.errors.length() > 0 || !has_data(result) {
    raise fail_response(self.name, result, now_ms)
  }
  decode_data(self.name, self.result, result.data.unwrap_or(Json::null()))
}

///|
fn[V, R] Operation::decode_partial(
  self : Operation[V, R],
  result : ExecutionResult,
  now_ms : Int64,
) -> PartialResult[R] raise GraphQLClientError {
  if !is_status_ok(result) || !has_data(result) {
    raise fail_response(self.name, result, now_ms)
  }
  {
    data: decode_data(
      self.name,
      self.result,
      result.data.unwrap_or(Json::null()),
    ),
    errors: result.errors,
    result,
  }
}

///|
/// Decode a transport answer as a GraphQL response.
fn decode_response(
  op : String,
  response : ProtocolResponse,
) -> ExecutionResult raise GraphQLClientError {
  let not_graphql = (detail : String) => {
    client_error(op, DecodeError("Not a GraphQL response: \{detail}"))
  }
  guard response.body is Object(m) else {
    raise not_graphql("expected an object, got \{js_inspect(response.body)}")
  }
  let errors = match m.get("errors") {
    None => []
    Some(Array(items)) => {
      let out = []
      for i, item in items {
        match GraphQLError::from_json(item) {
          Some(e) => out.push(e)
          None => raise not_graphql("errors[\{i}] is not a GraphQL error")
        }
      }
      out
    }
    Some(_) => raise not_graphql("errors is not an array")
  }
  let extensions = match m.get("extensions") {
    None => None
    Some(Object(e)) => Some(e)
    Some(_) => raise not_graphql("extensions is not an object")
  }
  {
    data: m.get("data"),
    errors,
    extensions,
    status: response.status,
    headers: response.headers,
  }
}

///|
fn GraphQLClient::chain(
  self : GraphQLClient,
  op : AnyOperation,
) -> Array[GraphQLMiddleware] raise GraphQLClientError {
  match self.group {
    None => op.middlewares
    Some(g) => {
      if !g.contains(op.name) {
        raise client_error(
          op.name,
          EncodeError("operation \{op.name} is not part of the client's group"),
        )
      }
      [..g.middlewares_for(op.name), ..op.middlewares]
    }
  }
}

///|
fn[V, R] GraphQLClient::build_request(
  op : Operation[V, R],
  variables : V,
  headers : ArrayView[(String, String)],
  url_params : ArrayView[(String, String)],
) -> GraphQLRequest raise GraphQLClientError {
  let encoded = op.variables.encode(variables) catch {
    err => raise client_error(op.name, EncodeError(schema_message(err)))
  }
  GraphQLRequest::make(
    op.kind,
    op.document,
    op.name,
    variables=encoded,
    headers=@Http.Headers::from_input(headers),
    url_params=@Http.UrlParams::make(url_params),
  )
}

///|
/// Run a request through the middlewares and the transport.
async fn GraphQLClient::run_request(
  self : GraphQLClient,
  op : AnyOperation,
  request : GraphQLRequest,
) -> ExecutionResult {
  let chain = self.chain(op)
  guard self.backend is Live(protocol) else {
    raise client_error(op.name, EncodeError("test clients have no transport"))
  }
  let run : Ref[async (Int32, GraphQLRequest) -> ExecutionResult] = {
    val: (_, _) => raise Failure("unreachable"),
  }
  run.val = (index, request) => {
    if index == chain.length() {
      match protocol.execute(request) {
        Success(response) => decode_response(op.name, response)
        Failure(t) => raise client_error(op.name, TransportError(t))
        other =>
          raise client_error(
            op.name,
            TransportError(
              TransportError::make(
                "The request was interrupted: \{@debug.to_string(other.cancel_reason())}",
              ),
            ),
          )
      }
    } else {
      (chain[index].execute_fn)(op, request, r => (run.val)(index + 1, r))
    }
  }
  (run.val)(0, request)
}

///|
fn GraphQLClient::subscribe_request(
  self : GraphQLClient,
  op : AnyOperation,
  chain : Array[GraphQLMiddleware],
  protocol : GraphQLProtocol,
  request : GraphQLRequest,
) -> @Stream.Stream[ExecutionResult, GraphQLClientError] {
  ignore(self)
  let run : Ref[
    (Int32, GraphQLRequest) -> @Stream.Stream[
      ExecutionResult,
      GraphQLClientError,
    ],
  ] = { val: (_, _) => @Stream.Stream::empty(), }
  run.val = (index, request) => {
    if index == chain.length() {
      protocol
      .subscribe(request)
      .map_error(t => client_error(op.name, TransportError(t)))
      .map_async(response => {
        Success(decode_response(op.name, response)) catch {
          err => client_outcome(err)
        }
      })
    } else {
      (chain[index].subscribe_fn)(op, request, r => (run.val)(index + 1, r))
    }
  }
  (run.val)(0, request)
}

///|
fn TestHandlers::find(
  self : TestHandlers,
  name : String,
) -> TestHandler raise Failure {
  match self.handlers.get(name) {
    Some(h) => h
    None => raise Failure("GraphQLClient: Unimplemented operation \"\{name}\"")
  }
}

///|
/// Run the query or mutation `op` with `variables` and decode its data;
/// GraphQL errors, missing data, non-2xx statuses and decoding failures
/// fail the call.
pub async fn[V, R] GraphQLClient::execute(
  self : GraphQLClient,
  op : Operation[V, R],
  variables : V,
  headers~ : ArrayView[(String, String)] = [],
  url_params~ : ArrayView[(String, String)] = [],
) -> @Concurrent.Outcome[R, GraphQLClientError] noraise {
  Success(
    op.decode_strict(
      self.execute_result(op, variables, headers~, url_params~),
      self.clock.now_ms(),
    ),
  ) catch {
    err => client_outcome(err)
  }
}

///|
/// Like `execute`, but data with errors succeeds as a `PartialResult`
/// (Effect `partial: true`).
pub async fn[V, R] GraphQLClient::execute_partial(
  self : GraphQLClient,
  op : Operation[V, R],
  variables : V,
  headers~ : ArrayView[(String, String)] = [],
  url_params~ : ArrayView[(String, String)] = [],
) -> @Concurrent.Outcome[PartialResult[R], GraphQLClientError] noraise {
  Success(
    op.decode_partial(
      self.execute_result(op, variables, headers~, url_params~),
      self.clock.now_ms(),
    ),
  ) catch {
    err => client_outcome(err)
  }
}

///|
async fn[V, R] GraphQLClient::execute_result(
  self : GraphQLClient,
  op : Operation[V, R],
  variables : V,
  headers~ : ArrayView[(String, String)],
  url_params~ : ArrayView[(String, String)],
) -> ExecutionResult {
  if op.kind is Subscription {
    raise Failure("\{op.name} is a subscription: use subscribe")
  }
  match self.backend {
    Live(_) => {
      let request = GraphQLClient::build_request(
        op, variables, headers, url_params,
      )
      self.run_request(op.erase(), request)
    }
    Test(handlers) => {
      self.chain(op.erase()) |> ignore
      let handler = handlers.find(op.name)
      guard handler.execute is Some(run) else {
        raise Failure("GraphQLClient: Unimplemented operation \"\{op.name}\"")
      }
      let vars = op.variables.encode(variables) catch {
        err => raise client_error(op.name, EncodeError(schema_message(err)))
      }
      let data = run(vars, {
        headers: headers.to_owned(),
        url_params: url_params.to_owned(),
      })
      ExecutionResult::make(data~)
    }
  }
}

///|
/// Run the subscription `op`: a stream of decoded `data`, one per
/// event. Retryable failures re-subscribe following the client's
/// subscription retry schedule.
pub fn[V, R] GraphQLClient::subscribe(
  self : GraphQLClient,
  op : Operation[V, R],
  variables : V,
  headers~ : ArrayView[(String, String)] = [],
  url_params~ : ArrayView[(String, String)] = [],
) -> @Stream.Stream[R, GraphQLClientError] {
  let headers = headers.to_owned()
  let url_params = url_params.to_owned()
  match self.backend {
    Test(handlers) =>
      @Stream.Stream::unwrap(() => {
        let handler = handlers.find(op.name) catch {
          err => return Defect(defect(error_message(err)))
        }
        guard handler.subscribe is Some(run) else {
          return Defect(
            defect("GraphQLClient: Unimplemented operation \"\{op.name}\""),
          )
        }
        let vars = op.variables.encode(variables) catch {
          err =>
            return Failure(
              client_error(op.name, EncodeError(schema_message(err))),
            )
        }
        Success(
          run(vars, { headers, url_params, }).map_async(data => {
            Success(decode_data(op.name, op.result, data)) catch {
              err => client_outcome(err)
            }
          }),
        )
      })
    Live(protocol) => {
      let clock = self.clock
      @Stream.Stream::unwrap(() => {
        let erased = op.erase()
        let started = try {
          let chain = self.chain(erased)
          let request = GraphQLClient::build_request(
            op, variables, headers, url_params,
          )
          self.subscribe_request(erased, chain, protocol, request)
        } catch {
          err => return client_outcome(err)
        }
        Success(started)
      })
      .map_async(result => {
        Success(op.decode_strict(result, clock.now_ms())) catch {
          err => client_outcome(err)
        }
      })
      .retry(self.retry, clock~)
    }
  }
}

///|
/// The `pageInfo` of a Relay connection.
pub(all) struct PageInfo {
  has_next_page : Bool
  end_cursor : String?
}

///|
/// A Relay connection with `nodes`.
pub(all) struct NodesConnection[N] {
  page_info : PageInfo
  nodes : Array[N]?
}

///|
/// The pages of a cursor-paginated query (Effect `GraphQLClient.pages`):
/// `variables(after)` builds the variables of each page (`None` for the
/// first), `connection` picks the connection from the data. A null
/// connection on the first page gives no pages; a null connection later, a
/// next page without `endCursor`, or a cursor that does not advance fail
/// with `PaginationError`.
pub fn[V, R, C] GraphQLClient::pages(
  self : GraphQLClient,
  op : Operation[V, R],
  variables : (String?) -> V,
  connection : (R) -> C?,
  page_info : (C) -> PageInfo,
  headers~ : ArrayView[(String, String)] = [],
  url_params~ : ArrayView[(String, String)] = [],
) -> @Stream.Stream[C, GraphQLClientError] {
  let headers = headers.to_owned()
  let url_params = url_params.to_owned()
  @Stream.Stream::paginate_async(None, (after : String?) => {
    let result = match
      self.execute(op, variables(after), headers~, url_params~) {
      Success(r) => r
      Failure(e) => return Failure(e)
      Defect(d) => return Defect(d)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
    }
    let pagination_error = (description : String) => {
      client_error(op.name, PaginationError(description~, cursor=after))
    }
    guard connection(result) is Some(conn) else {
      return if after is None {
        Success(([], None))
      } else {
        Failure(
          pagination_error("The connection was null on a page after the first"),
        )
      }
    }
    let info = page_info(conn)
    if !info.has_next_page {
      return Success(([conn], None))
    }
    guard info.end_cursor is Some(cursor) else {
      return Failure(
        pagination_error("hasNextPage is true but endCursor is null"),
      )
    }
    if Some(cursor) == after {
      return Failure(
        pagination_error("endCursor \"\{cursor}\" did not advance"),
      )
    }
    Success(([conn], Some(Some(cursor))))
  })
}

///|
/// The nodes of all pages of a cursor-paginated query (Effect
/// `GraphQLClient.items`).
pub fn[V, R, N] GraphQLClient::items(
  self : GraphQLClient,
  op : Operation[V, R],
  variables : (String?) -> V,
  connection : (R) -> NodesConnection[N]?,
  headers~ : ArrayView[(String, String)] = [],
  url_params~ : ArrayView[(String, String)] = [],
) -> @Stream.Stream[N, GraphQLClientError] {
  self
  .pages(op, variables, connection, c => c.page_info, headers~, url_params~)
  .flat_map(c => @Stream.Stream::from_iter(c.nodes.unwrap_or([]).iter()))
}
