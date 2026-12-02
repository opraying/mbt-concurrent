/// - **Overlay**: http-api — Schema-validated `HttpApi` definition of the todo service and its handlers (CRUD, health, readiness).

///|
/// Endpoint definitions of the todo HTTP API. Server handlers and typed
/// clients (`@HttpApi.HttpApiClient`) are both derived from these values.
pub struct TodoApi {
  api : @HttpApi.HttpApi
  list_todos : @HttpApi.HttpApiEndpoint[
    Unit,
    TodoQuery,
    Unit,
    Unit,
    Array[Todo],
    @HttpApi.HttpApiError,
  ]
  get_todo : @HttpApi.HttpApiEndpoint[
    Int32,
    Unit,
    Unit,
    Unit,
    Todo,
    @HttpApi.HttpApiError,
  ]
  create_todo : @HttpApi.HttpApiEndpoint[
    Unit,
    Unit,
    Unit,
    NewTodo,
    Todo,
    @HttpApi.HttpApiError,
  ]
  update_todo : @HttpApi.HttpApiEndpoint[
    Int32,
    Unit,
    Unit,
    TodoPatch,
    Todo,
    @HttpApi.HttpApiError,
  ]
  delete_todo : @HttpApi.HttpApiEndpoint[
    Int32,
    Unit,
    Unit,
    Unit,
    Unit,
    @HttpApi.HttpApiError,
  ]
  health : @HttpApi.HttpApiEndpoint[
    Unit,
    Unit,
    Unit,
    Unit,
    HealthStatus,
    @HttpApi.HttpApiError,
  ]
  ready : @HttpApi.HttpApiEndpoint[
    Unit,
    Unit,
    Unit,
    Unit,
    HealthStatus,
    @HttpApi.HttpApiError,
  ]
}

///|
/// Declare the typed error statuses an endpoint may answer with.
fn[P, Q, H, B, S] with_errors(
  ep : @HttpApi.HttpApiEndpoint[P, Q, H, B, S, @HttpApi.HttpApiError],
  statuses : ArrayView[Int32],
) -> @HttpApi.HttpApiEndpoint[P, Q, H, B, S, @HttpApi.HttpApiError] {
  let mut out = ep
  for status in statuses {
    out = out.add_error_for_status(@HttpApi.HttpApiError::schema(), status~, status_of=e => {
      e.status()
    })
  }
  out
}

///|
/// Build the API definition.
pub fn TodoApi::make() -> TodoApi {
  let list_todos = @HttpApi.HttpApiEndpoint::get("listTodos", "/todos")
    .set_url_params(TodoQuery::schema())
    .add_success(@Schema.Schema::array(Todo::schema()))
    .annotate(summary="List todos, ordered by id")
    |> with_errors([400, 503])
  let get_todo = @HttpApi.HttpApiEndpoint::get("getTodo", "/todos/:id")
    .set_path(todo_id_path_schema())
    .add_success(Todo::schema())
    |> with_errors([400, 404, 503])
  let create_todo = @HttpApi.HttpApiEndpoint::post("createTodo", "/todos")
    .set_payload(NewTodo::schema())
    .add_success(Todo::schema(), status=201)
    |> with_errors([400, 503])
  let update_todo = @HttpApi.HttpApiEndpoint::patch("updateTodo", "/todos/:id")
    .set_path(todo_id_path_schema())
    .set_payload(TodoPatch::schema())
    .add_success(Todo::schema())
    |> with_errors([400, 404, 503])
  let delete_todo = @HttpApi.HttpApiEndpoint::del("deleteTodo", "/todos/:id")
    .set_path(todo_id_path_schema())
    .add_success_schema(@HttpApi.HttpApiSchema::no_content())
    |> with_errors([400, 404, 503])
  let health = @HttpApi.HttpApiEndpoint::get("health", "/healthz").add_success(
    HealthStatus::schema(),
  )
  let ready = @HttpApi.HttpApiEndpoint::get("ready", "/readyz").add_success(
      HealthStatus::schema(),
    )
    |> with_errors([503])
  let api = @HttpApi.HttpApi::make("TodoApi")
    .annotate(title="Todo API", version="1.0.0")
    .add(
      @HttpApi.HttpApiGroup::make("todos")
      .add(list_todos)
      .add(get_todo)
      .add(create_todo)
      .add(update_todo)
      .add(delete_todo),
    )
    .add(@HttpApi.HttpApiGroup::make("system").add(health).add(ready))
  {
    api,
    list_todos,
    get_todo,
    create_todo,
    update_todo,
    delete_todo,
    health,
    ready,
  }
}

///|
/// Mutable serving state observed by the readiness probe.
pub struct ServingState {
  priv mut draining : Bool
}

///|
/// A fresh state: serving, not draining.
pub fn ServingState::new() -> ServingState {
  { draining: false, }
}

///|
/// Mark the server as shutting down: `/readyz` answers 503 from now on.
pub fn ServingState::start_draining(self : ServingState) -> Unit {
  self.draining = true
}

///|
/// Whether shutdown has started.
pub fn ServingState::is_draining(self : ServingState) -> Bool {
  self.draining
}

///|
/// Readiness: not draining, store reachable and migrated.
pub async fn readiness(
  store : TodoStore,
  state : ServingState,
) -> @Concurrent.Outcome[HealthStatus, @HttpApi.HttpApiError] noraise {
  let checks : Map[String, String] = Map([])
  let mut ok = true
  if state.is_draining() {
    checks["serving"] = "draining"
    ok = false
  } else {
    checks["serving"] = "ok"
  }
  match store.schema_version() {
    Success(v) if v == current_schema_version => checks["store"] = "ok"
    Success(v) => {
      checks["store"] = "schema v\{v}, need v\{current_schema_version} (run migrate)"
      ok = false
    }
    other => {
      checks["store"] = "unavailable: \{other}"
      ok = false
    }
  }
  if ok {
    Success({ status: "ready", checks, })
  } else {
    let detail = checks.iter().map(kv => "\{kv.0}=\{kv.1}").collect().join(", ")
    Failure(@HttpApi.HttpApiError::service_unavailable(message=detail))
  }
}

///|
/// Build the HTTP router: the HttpApi handlers, `/openapi.json`, the
/// Prometheus `/metrics` endpoint and the RPC endpoint (`POST /rpc`).
pub fn http_router(
  store : TodoStore,
  telemetry : Telemetry,
  state : ServingState,
) -> @Http.HttpRouter {
  let t = TodoApi::make()
  let api_error = (e : TodoError) => e.to_api_error()
  let builder = @HttpApi.HttpApiBuilder::make(t.api)
    .handle(t.list_todos, req => {
      store.list(query=req.url_params).map_error(api_error)
    })
    .handle(t.get_todo, req => store.get(req.path).map_error(api_error))
    .handle(t.create_todo, req => {
      let out = store.create(req.payload)
      if out is Success(todo) {
        telemetry.logger.info("todo created", annotations=[
          ("todo_id", todo.id.to_string()),
        ])
      }
      out.map_error(api_error)
    })
    .handle(t.update_todo, req => {
      store.update(req.path, req.payload).map_error(api_error)
    })
    .handle(t.delete_todo, req => store.delete(req.path).map_error(api_error))
    .handle(t.health, _req => Success({ status: "ok", checks: Map([]), }))
    .handle(t.ready, _req => readiness(store, state))
  let openapi = @HttpApi.OpenApi::from_api_json(t.api)
  builder
  .to_router()
  .get("/openapi.json", _req => Success(@Http.HttpServerResponse::json(openapi)))
  .concat(
    @Otlp.PrometheusMetrics::to_router(telemetry.registry, path="/metrics"),
  )
  .concat(rpc_router(store))
}
