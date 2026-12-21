// Differential oracle test for Effect 4.2.0 sql/SqlSchema (findAll, findNonEmpty,
// findOne, findOneOption, void) and sql/SqlResolver (ordered, grouped, findById,
// void). Fixture: scripts/oracle/suites/sql.mjs (34 cases).

///|
struct OsqlUser {
  id : Int32
  name : String
}

///|
fn osql_user_schema() -> @Schema.Schema[OsqlUser] {
  @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=(id, name) => { id, name, },
    deconstruct=u => (u.id, u.name),
  )
}

///|
fn osql_pos_user_schema() -> @Schema.Schema[OsqlUser] {
  @Schema.Schema::struct2(
    @Schema.Field::required(
      "id",
      @Schema.Schema::int().check(@Schema.is_greater_than(0)),
    ),
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=(id, name) => { id, name, },
    deconstruct=u => (u.id, u.name),
  )
}

///|
fn osql_pos() -> @Schema.Schema[Int32] {
  @Schema.Schema::int().check(@Schema.is_greater_than(0))
}

///|
fn osql_name() -> @Schema.Schema[String] {
  @Schema.Schema::string().check(@Schema.is_min_length(2))
}

///|
fn osql_user_json(u : OsqlUser) -> Json {
  Json::object({
    "id": Json::number(u.id.to_double()),
    "name": Json::string(u.name),
  })
}

///|
fn osql_row(j : Json) -> @Sql.Row raise {
  guard j is Object(o) else { fail("sql oracle: row is not an object") }
  @Sql.Row::from_pairs(
    o.iter().map(p => (p.0, @Sql.SqlValue::from_json(p.1))).to_array(),
  )
}

///|
fn osql_field(input : Json, key : String) -> Json {
  match input {
    Object(o) => o.get(key).unwrap_or(Json::null())
    _ => Json::null()
  }
}

///|
fn osql_str(input : Json, key : String) -> String {
  match osql_field(input, key) {
    String(s) => s
    _ => ""
  }
}

///|
fn osql_int(j : Json) -> Int32 {
  match j {
    Number(n, ..) => n.to_int()
    _ => 0
  }
}

///|
/// Scripted execute rows for the encoded inputs (mirrors the suite).
fn osql_rows(
  spec : Json,
  inputs : Array[Json],
) -> @Concurrent.Outcome[Array[@Sql.Row], @Sql.SqlError] raise {
  let ex = osql_field(spec, "execute")
  if osql_field(ex, "fail") is True {
    return Failure(@Sql.SqlError::unknown("db down"))
  }
  let missing = osql_field(ex, "missing")
  let rows : Array[Json] = match osql_str(ex, "rowsFrom") {
    "users" =>
      inputs
      .filter(i => i != missing)
      .map(i => {
        Json::object({
          "id": i,
          "name": Json::string("u" + osql_int(i).to_string()),
        })
      })
    "ordered" =>
      inputs.mapi((k, i) => {
        Json::object({
          "id": Json::number((k + 100).to_double()),
          "name": Json::string("r" + osql_int(i).to_string()),
        })
      })
    _ =>
      match osql_field(ex, "rows") {
        Array(rs) => rs
        _ => []
      }
  }
  Success(rows.map(osql_row))
}

///|
fn osql_error_json(e : @Sql.SqlSchemaError) -> Json {
  match e {
    Sql(err) =>
      Json::object({
        "error": Json::string("SqlError"),
        "reason": Json::string(err.reason().tag()),
        "message": Json::string(err.message()),
      })
    Schema(e) =>
      Json::object({
        "error": Json::string("SchemaError"),
        "message": Json::string(e.issue().format(report_input=false)),
      })
    NoSuchElement => Json::object({ "error": Json::string("NoSuchElement") })
    ResultLengthMismatch(expected~, actual~) =>
      Json::object({
        "error": Json::string("ResultLengthMismatch"),
        "expected": Json::number(expected.to_double()),
        "actual": Json::number(actual.to_double()),
      })
  }
}

///|
fn osql_outcome_json(
  o : @Concurrent.Outcome[Json, @Sql.SqlSchemaError],
) -> Json {
  match o {
    Success(v) => Json::object({ "ok": v })
    Failure(e) => Json::object({ "fail": osql_error_json(e) })
    Defect(d) =>
      Json::object({
        "cause": Json::array([Json::object({ "die": Json::string(d.message) })]),
      })
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      Json::object({
        "cause": Json::array([
          Json::object({ "interrupt": Json::boolean(true) }),
        ]),
      })
    FailureWithCleanup(e, _) => Json::object({ "fail": osql_error_json(e) })
  }
}

///|
fn osql_users_json(us : Array[OsqlUser]) -> Json {
  Json::array(us.map(osql_user_json))
}

///|
fn osql_opt_json(o : OsqlUser?) -> Json {
  match o {
    Some(u) => Json::object({ "some": osql_user_json(u) })
    None => Json::null()
  }
}

///|
async fn osql_run_schema(spec : Json) -> Json {
  let calls : Array[Json] = []
  let execute : async (Json) -> @Concurrent.Outcome[
    Array[@Sql.Row],
    @Sql.SqlError,
  ] noraise = encoded => {
    calls.push(Json::array([encoded]))
    osql_rows(spec, [encoded]) catch {
      _ => Failure(@Sql.SqlError::unknown("oracle row error"))
    }
  }
  let f = osql_str(spec, "fn")
  let req_schema = osql_str(spec, "request")
  let req = osql_field(spec, "req")
  let user = if osql_str(spec, "result") == "posUser" {
    osql_pos_user_schema()
  } else {
    osql_user_schema()
  }
  let result : Json = match f {
    "findAll" | "findNonEmpty" => {
      let run = if f == "findAll" {
        @Sql.find_all(request=osql_pos(), result=user, execute~)
      } else {
        @Sql.find_non_empty(request=osql_pos(), result=user, execute~)
      }
      osql_outcome_json(run(osql_int(req)).map(osql_users_json))
    }
    "findOne" =>
      if req_schema == "name" {
        let run = @Sql.find_one(request=osql_name(), result=user, execute~)
        let s = match req {
          String(s) => s
          _ => ""
        }
        osql_outcome_json(run(s).map(osql_user_json))
      } else {
        let run = @Sql.find_one(request=osql_pos(), result=user, execute~)
        osql_outcome_json(run(osql_int(req)).map(osql_user_json))
      }
    "findOneOption" =>
      if req_schema == "posUser" {
        let run = @Sql.find_one_option(
          request=osql_pos_user_schema(),
          result=user,
          execute~,
        )
        let u : OsqlUser = {
          id: osql_int(osql_field(req, "id")),
          name: osql_str(req, "name"),
        }
        osql_outcome_json(run(u).map(osql_opt_json))
      } else {
        let run = @Sql.find_one_option(
          request=osql_pos(),
          result=user,
          execute~,
        )
        osql_outcome_json(run(osql_int(req)).map(osql_opt_json))
      }
    "void" => {
      let run = @Sql.void_(request=osql_pos(), execute~)
      osql_outcome_json(run(osql_int(req)).map(_ => Json::null()))
    }
    _ => fail("sql oracle: unknown SqlSchema fn " + f)
  }
  Json::object({ "result": result, "calls": Json::array(calls) })
}

///|
async fn osql_run_resolver(spec : Json) -> Json {
  let calls : Array[Json] = []
  let execute : async (Array[Json]) -> @Concurrent.Outcome[
    Array[@Sql.Row],
    @Sql.SqlError,
  ] noraise = inputs => {
    calls.push(Json::array(inputs))
    osql_rows(spec, inputs) catch {
      _ => Failure(@Sql.SqlError::unknown("oracle row error"))
    }
  }
  let reqs : Array[Int32] = match osql_field(spec, "reqs") {
    Array(xs) => xs.map(osql_int)
    _ => []
  }
  let user = osql_user_schema()
  let results : Array[Json] = match osql_str(spec, "fn") {
    "ordered" => {
      let r = @Sql.ordered(request=osql_pos(), result=user, execute~)
      r
      .request_all(reqs)
      .map(e => osql_outcome_json(e.to_outcome().map(osql_user_json)))
    }
    "grouped" => {
      let r = @Sql.grouped(
        request=osql_pos(),
        request_group_key=k => k,
        result=user,
        result_group_key=(u, _) => u.id,
        execute~,
      )
      r
      .request_all(reqs)
      .map(e => osql_outcome_json(e.to_outcome().map(osql_users_json)))
    }
    "findById" => {
      let r = @Sql.find_by_id(
        id=osql_pos(),
        result=user,
        result_id=(u, _) => u.id,
        execute~,
      )
      r
      .request_all(reqs)
      .map(e => osql_outcome_json(e.to_outcome().map(osql_user_json)))
    }
    "void" => {
      let r = @Sql.void_resolver(request=osql_pos(), execute~)
      r
      .request_all(reqs)
      .map(e => osql_outcome_json(e.to_outcome().map(_ => Json::null())))
    }
    f => fail("sql oracle: unknown SqlResolver fn " + f)
  }
  Json::object({ "results": Json::array(results), "calls": Json::array(calls) })
}

///|
async test "oracle sql: SqlSchema and SqlResolver match Effect 4.2.0" {
  let results : Map[String, Json] = Map([])
  let doc = @json.parse(oracle_sql_fixture)
  guard doc is Object(top) && top.get("cases") is Some(Array(cases)) else {
    fail("sql oracle: malformed fixture")
  }
  for c in cases {
    guard c is Object(o) &&
      o.get("id") is Some(String(id)) &&
      o.get("op") is Some(String(op)) else {
      fail("sql oracle: malformed case")
    }
    let input = o.get("in").unwrap_or(Json::null())
    results[id] = if op == "schema" {
      osql_run_schema(input)
    } else {
      osql_run_resolver(input)
    }
  }
  oracle_check("sql", oracle_sql_fixture, oracle_sql_allowlist, (_op, input) => {
    for c in cases {
      if c is Object(o) &&
        o.get("in") == Some(input) &&
        o.get("id") is Some(String(id)) &&
        results.get(id) is Some(r) {
        return r
      }
    }
    fail("sql oracle: unknown input " + input.stringify())
  })
}
