/// - **Overlay**: rpc — The todo operations as an `@Rpc.RpcGroup` served over HTTP at `POST /rpc`.

///|
/// RPC definitions mirroring the HTTP API (same store, same validation).
pub struct TodoRpcs {
  group : @Rpc.RpcGroup
  list_todos : @Rpc.Rpc[TodoQuery, Array[Todo], TodoError]
  get_todo : @Rpc.Rpc[Int32, Todo, TodoError]
  create_todo : @Rpc.Rpc[NewTodo, Todo, TodoError]
  update_todo : @Rpc.Rpc[TodoUpdate, Todo, TodoError]
  delete_todo : @Rpc.Rpc[Int32, Unit, TodoError]
}

///|
/// Build the RPC group.
pub fn TodoRpcs::make() -> TodoRpcs {
  let list_todos = @Rpc.Rpc::make(
    "ListTodos",
    payload=TodoQuery::rpc_schema(),
    success=@Schema.Schema::array(Todo::schema()),
    error=TodoError::schema(),
  )
  let get_todo = @Rpc.Rpc::make(
    "GetTodo",
    payload=@Schema.Schema::int(),
    success=Todo::schema(),
    error=TodoError::schema(),
  )
  let create_todo = @Rpc.Rpc::make(
    "CreateTodo",
    payload=NewTodo::schema(),
    success=Todo::schema(),
    error=TodoError::schema(),
  )
  let update_todo = @Rpc.Rpc::make(
    "UpdateTodo",
    payload=TodoUpdate::schema(),
    success=Todo::schema(),
    error=TodoError::schema(),
  )
  let delete_todo = @Rpc.Rpc::make(
    "DeleteTodo",
    payload=@Schema.Schema::int(),
    success=@Schema.Schema::null(),
    error=TodoError::schema(),
  )
  let group = @Rpc.RpcGroup::empty()
    .add(list_todos)
    .add(get_todo)
    .add(create_todo)
    .add(update_todo)
    .add(delete_todo)
  { group, list_todos, get_todo, create_todo, update_todo, delete_todo, }
}

///|
/// JSON (not query-string) schema of `TodoQuery` used as an RPC payload.
pub fn TodoQuery::rpc_schema() -> @Schema.Schema[TodoQuery] {
  @Schema.Schema::struct2(
    @Schema.Field::optional("done", @Schema.Schema::bool()),
    @Schema.Field::optional("limit", @Schema.Schema::int()),
    build=(done, limit) => { done, limit, },
    deconstruct=q => (q.done, q.limit),
  )
}

///|
/// Server-side handlers of `TodoRpcs` backed by `store`.
pub fn TodoRpcs::handlers(
  self : TodoRpcs,
  store : TodoStore,
) -> @Rpc.RpcHandlers {
  @Rpc.RpcHandlers::empty()
  .handle(self.list_todos, (q, _ctx) => store.list(query=q))
  .handle(self.get_todo, (id, _ctx) => store.get(id))
  .handle(self.create_todo, (input, _ctx) => store.create(input))
  .handle(self.update_todo, (u, _ctx) => store.update(u.id, u.patch))
  .handle(self.delete_todo, (id, _ctx) => store.delete(id))
}

///|
/// HTTP router serving the RPC group at `POST /rpc` (NDJSON framing).
pub fn rpc_router(store : TodoStore) -> @Http.HttpRouter {
  let rpcs = TodoRpcs::make()
  @Rpc.RpcServer::to_http_router(
    rpcs.group,
    rpcs.handlers(store),
    path="/rpc",
    serialization=@Rpc.RpcSerialization::ndjson(),
  )
}
