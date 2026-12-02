/// - **Overlay**: domain — Todo domain model, Schema codecs and typed service errors of the reference service.

///|
/// One todo item as stored and returned by the API.
#derive(Eq, Debug)
pub(all) struct Todo {
  id : Int32
  title : String
  done : Bool
  created_at_ms : Int64
}

///|
/// Payload of `POST /todos` and the `CreateTodo` RPC.
#derive(Eq, Debug)
pub(all) struct NewTodo {
  title : String
}

///|
/// Payload of `PATCH /todos/:id`: every field is optional.
#derive(Eq, Debug)
pub(all) struct TodoPatch {
  title : String?
  done : Bool?
}

///|
/// Query string of `GET /todos`.
#derive(Eq, Debug)
pub(all) struct TodoQuery {
  done : Bool?
  limit : Int32?
}

///|
/// Payload of the `UpdateTodo` RPC (the HTTP route carries the id in the path).
#derive(Eq, Debug)
pub(all) struct TodoUpdate {
  id : Int32
  patch : TodoPatch
}

///|
/// Body of the health and readiness endpoints.
#derive(Eq, Debug)
pub(all) struct HealthStatus {
  status : String
  checks : Map[String, String]
}

///|
/// Version reported by `todo --version`.
pub let version : String = "1.0.0"

///|
/// Longest accepted todo title, in UTF-16 code units.
pub let max_title_length : Int32 = 200

///|
/// Typed failures of the todo store and service.
#derive(Eq, Debug)
pub(all) enum TodoError {
  NotFound(Int32)
  Invalid(String)
  Unavailable(String)
}

///|
/// Human readable description of a `TodoError`.
pub fn TodoError::message(self : TodoError) -> String {
  match self {
    NotFound(id) => "todo \{id} not found"
    Invalid(msg) => msg
    Unavailable(msg) => "store unavailable: \{msg}"
  }
}

///|
pub impl Show for TodoError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
/// Map a store error onto the HttpApi error it is reported as.
pub fn TodoError::to_api_error(self : TodoError) -> @HttpApi.HttpApiError {
  match self {
    NotFound(_) => @HttpApi.HttpApiError::not_found(message=self.message())
    Invalid(msg) => @HttpApi.HttpApiError::bad_request(message=msg)
    Unavailable(_) =>
      @HttpApi.HttpApiError::service_unavailable(message=self.message())
  }
}

///|
fn title_schema() -> @Schema.Schema[String] {
  @Schema.Schema::string()
  .check(@Schema.is_non_empty())
  .check(@Schema.is_max_length(max_title_length))
}

///|
/// Schema of a stored / returned `Todo`.
pub fn Todo::schema() -> @Schema.Schema[Todo] {
  @Schema.Schema::struct4(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("title", title_schema()),
    @Schema.Field::required("done", @Schema.Schema::bool()),
    @Schema.Field::required("created_at_ms", @Schema.Schema::int64()),
    build=(id, title, done, created_at_ms) => {
      id,
      title,
      done,
      created_at_ms,
    },
    deconstruct=t => (t.id, t.title, t.done, t.created_at_ms),
  )
}

///|
/// Schema of the create payload: a non-empty title of at most
/// `max_title_length` characters.
pub fn NewTodo::schema() -> @Schema.Schema[NewTodo] {
  @Schema.Schema::struct1(
    @Schema.Field::required("title", title_schema()),
    build=title => { title, },
    deconstruct=n => n.title,
  )
}

///|
/// Schema of the patch payload.
pub fn TodoPatch::schema() -> @Schema.Schema[TodoPatch] {
  @Schema.Schema::struct2(
    @Schema.Field::optional("title", title_schema()),
    @Schema.Field::optional("done", @Schema.Schema::bool()),
    build=(title, done) => { title, done, },
    deconstruct=p => (p.title, p.done),
  )
}

///|
/// Schema of the list query string (`?done=true&limit=10`).
pub fn TodoQuery::schema() -> @Schema.Schema[TodoQuery] {
  @Schema.Schema::struct2(
    @Schema.Field::optional("done", @Schema.Schema::bool_from_string()),
    @Schema.Field::optional(
      "limit",
      @Schema.Schema::int_from_string()
      .check(@Schema.is_greater_than_or_equal_to(1))
      .check(@Schema.is_less_than_or_equal_to(1000)),
    ),
    build=(done, limit) => { done, limit, },
    deconstruct=q => (q.done, q.limit),
  )
}

///|
/// Schema of the `UpdateTodo` RPC payload.
pub fn TodoUpdate::schema() -> @Schema.Schema[TodoUpdate] {
  @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("patch", TodoPatch::schema()),
    build=(id, patch) => { id, patch, },
    deconstruct=u => (u.id, u.patch),
  )
}

///|
/// Schema of the `/todos/:id` path parameters.
pub fn todo_id_path_schema() -> @Schema.Schema[Int32] {
  @Schema.Schema::struct1(
    @Schema.Field::required(
      "id",
      @Schema.Schema::int_from_string().check(
        @Schema.is_greater_than_or_equal_to(1),
      ),
    ),
    build=id => id,
    deconstruct=id => id,
  )
}

///|
/// Schema of the health and readiness bodies.
pub fn HealthStatus::schema() -> @Schema.Schema[HealthStatus] {
  @Schema.Schema::struct2(
    @Schema.Field::required("status", @Schema.Schema::string()),
    @Schema.Field::required(
      "checks",
      @Schema.Schema::record(@Schema.Schema::string()),
    ),
    build=(status, checks) => { status, checks, },
    deconstruct=h => (h.status, h.checks),
  )
}

///|
/// Schema of the typed RPC error (`TodoError`), encoded as a tagged object
/// `{"_tag": "NotFound" | "Invalid" | "Unavailable", "id"?: Int, "message": String}`.
pub fn TodoError::schema() -> @Schema.Schema[TodoError] {
  @Schema.Schema::struct3(
    @Schema.Field::required(
      "_tag",
      @Schema.Schema::literals(["NotFound", "Invalid", "Unavailable"]),
    ),
    @Schema.Field::optional("id", @Schema.Schema::int()),
    @Schema.Field::required("message", @Schema.Schema::string()),
    build=(tag, id, message) => {
      match tag {
        "NotFound" => NotFound(id.unwrap_or(0))
        "Invalid" => Invalid(message)
        _ => Unavailable(message)
      }
    },
    deconstruct=e => {
      match e {
        NotFound(id) => ("NotFound", Some(id), e.message())
        Invalid(m) => ("Invalid", None, m)
        Unavailable(m) => ("Unavailable", None, m)
      }
    },
  )
}
