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
    "orderedShort" =>
      inputs[1:]
      .iter()
      .mapi((k, i) => {
        Json::object({
          "id": Json::number((k + 100).to_double()),
          "name": Json::string("r" + osql_int(i).to_string()),
        })
      })
      .collect()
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

///|
fn osql_snake(s : String) -> String {
  let buf = StringBuilder()
  for c in s {
    if c >= 'A' && c <= 'Z' {
      buf.write_char('_')
      buf.write_char((c.to_int() + 32).unsafe_to_char())
    } else {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
fn osql_mssql_escape(s : String) -> String {
  let parts = s
    .split(".")
    .map(p => "[" + p.to_owned().replace_all(old="]", new="]]") + "]")
    .collect()
  parts.join(".")
}

///|
fn osql_compiler(dialect : String, use_transform : Bool) -> @Sql.Compiler raise {
  let t : ((String) -> String)? = if use_transform {
    Some(osql_snake)
  } else {
    None
  }
  match dialect {
    "sqlite" =>
      match t {
        Some(f) => @Sql.Compiler::sqlite(transform=f)
        None => @Sql.Compiler::sqlite()
      }
    "pg" =>
      match t {
        Some(f) => @Sql.Compiler::pg(transform=f)
        None => @Sql.Compiler::pg()
      }
    "mysql" =>
      match t {
        Some(f) => @Sql.Compiler::mysql(transform=f)
        None => @Sql.Compiler::mysql()
      }
    "mssql" =>
      @Sql.Compiler::make(
        dialect=@Sql.Dialect::Mssql,
        placeholder=i => "@p" + i.to_string(),
        on_identifier=match t {
          Some(f) => (v, wt) => osql_mssql_escape(if wt { v } else { f(v) })
          None => (v, _) => osql_mssql_escape(v)
        },
        on_record_update=(placeholders, alias_, cols, values, _ret) => {
          let flat : Array[@Sql.SqlValue] = []
          for row in values {
            for v in row {
              flat.push(v)
            }
          }
          ("(values " + placeholders + ") AS " + alias_ + cols, flat)
        },
        on_custom=(_, _, _, _) => ("", []),
      )
    _ => fail("sql oracle: unknown dialect " + dialect)
  }
}

///|
fn osql_value_from_json(j : Json) -> @Sql.SqlValue {
  match j {
    Null => Null
    True => Bool(true)
    False => Bool(false)
    Number(n, ..) => {
      let i = n.to_int()
      if i.to_double() == n {
        Int(i.to_int64())
      } else {
        Double(n)
      }
    }
    String(s) => Text(s)
    Array(_) | Object(_) => Json(j)
  }
}

///|
fn osql_value_to_json(v : @Sql.SqlValue) -> Json {
  match v {
    Null => Json::null()
    Bool(b) => Json::boolean(b)
    Int(i) => Json::number(i.to_double())
    Double(f) => Json::number(f)
    Text(s) => Json::string(s)
    Bytes(bs) =>
      Json::array(
        bs.iter().map(b => Json::number(b.to_int().to_double())).collect(),
      )
    Json(j) => j
    _ => Json::string(v.to_string())
  }
}

///|
fn osql_row_pairs(j : Json) -> Array[(String, @Sql.SqlValue)] raise {
  guard j is Object(m) else { fail("sql oracle: expected row object") }
  let pairs : Array[(String, @Sql.SqlValue)] = []
  for k, v in m {
    pairs.push((k, osql_value_from_json(v)))
  }
  pairs
}

///|
fn osql_rows_pairs(j : Json) -> Array[Array[(String, @Sql.SqlValue)]] raise {
  guard j is Array(xs) else { fail("sql oracle: expected rows array") }
  let out : Array[Array[(String, @Sql.SqlValue)]] = []
  for x in xs {
    out.push(osql_row_pairs(x))
  }
  out
}

///|
fn osql_str_array(j : Json) -> Array[String] {
  match j {
    Array(xs) =>
      xs.map(x => {
        match x {
          String(s) => s
          _ => ""
        }
      })
    _ => []
  }
}

///|
fn osql_bool(spec : Json, key : String, default~ : Bool = false) -> Bool {
  match osql_field(spec, key) {
    True => true
    False => false
    _ => default
  }
}

///|
fn osql_update(expr : Json) -> @Sql.Fragment raise {
  let row = osql_row_pairs(osql_field(expr, "row"))
  let omit = osql_str_array(osql_field(expr, "omit"))
  if omit.is_empty() {
    @Sql.update(row)
  } else {
    @Sql.update(row, omit~)
  }
}

///|
fn osql_build_fragment(expr : Json) -> @Sql.Fragment raise {
  let s = @Sql.sql
  match osql_str(expr, "kind") {
    "selectBasic" =>
      s(["SELECT * FROM ", " WHERE id = ", " AND name = ", ""], [
        @Sql.identifier(osql_str(expr, "table")),
        @Sql.parameter(osql_value_from_json(osql_field(expr, "id"))),
        @Sql.parameter(osql_value_from_json(osql_field(expr, "name"))),
      ])
    "insert" =>
      s(["INSERT INTO ", " ", ""], [
        @Sql.identifier(osql_str(expr, "table")),
        @Sql.insert(osql_rows_pairs(osql_field(expr, "rows"))),
      ])
    "insertReturning" =>
      s(["INSERT INTO ", " ", ""], [
        @Sql.identifier(osql_str(expr, "table")),
        @Sql.insert(osql_rows_pairs(osql_field(expr, "rows"))).returning(
          osql_str(expr, "returning"),
        ),
      ])
    "update" => {
      let row = osql_row_pairs(osql_field(expr, "row"))
      let omit = osql_str_array(osql_field(expr, "omit"))
      let upd = if omit.is_empty() {
        @Sql.update(row)
      } else {
        @Sql.update(row, omit~)
      }
      s(["UPDATE ", " SET ", " WHERE id = ", ""], [
        @Sql.identifier(osql_str(expr, "table")),
        upd,
        @Sql.parameter(osql_value_from_json(osql_field(expr, "id"))),
      ])
    }
    "updateValues" =>
      s(["UPDATE ", " SET name = d.name FROM ", " WHERE ", ".id = d.id"], [
        @Sql.identifier(osql_str(expr, "table")),
        @Sql.update_values(
          osql_rows_pairs(osql_field(expr, "rows")),
          osql_str(expr, "alias"),
        ),
        @Sql.identifier(osql_str(expr, "table")),
      ])
    "inList" => {
      let vals : Array[@Sql.SqlValue] = match osql_field(expr, "values") {
        Array(xs) => {
          let a : Array[@Sql.SqlValue] = []
          for x in xs {
            a.push(osql_value_from_json(x))
          }
          a
        }
        _ => []
      }
      let not_frag = if osql_bool(expr, "not") {
        @Sql.literal("NOT ")
      } else {
        @Sql.literal("")
      }
      s(["SELECT * FROM t WHERE id ", "IN ", ""], [not_frag, @Sql.in_(vals)])
    }
    "inColumn" => {
      let vals : Array[@Sql.SqlValue] = match osql_field(expr, "values") {
        Array(xs) => {
          let a : Array[@Sql.SqlValue] = []
          for x in xs {
            a.push(osql_value_from_json(x))
          }
          a
        }
        _ => []
      }
      s(["SELECT * FROM t WHERE ", ""], [
        @Sql.in_column(osql_str(expr, "column"), vals),
      ])
    }
    "and" | "or" => {
      let conds : Array[@Sql.Fragment] = match osql_field(expr, "conds") {
        Array(xs) => {
          let a : Array[@Sql.Fragment] = []
          for c in xs {
            a.push(
              s(["", " = ", ""], [
                @Sql.identifier(osql_str(c, "col")),
                @Sql.parameter(osql_value_from_json(osql_field(c, "val"))),
              ]),
            )
          }
          a
        }
        _ => []
      }
      let combined = if osql_str(expr, "kind") == "and" {
        @Sql.and_(conds)
      } else {
        @Sql.or_(conds)
      }
      s(["SELECT * FROM t WHERE ", ""], [combined])
    }
    "csv" => {
      let frags : Array[@Sql.Fragment] = osql_str_array(
        osql_field(expr, "cols"),
      ).map(c => @Sql.identifier(c))
      let part = match osql_field(expr, "prefix") {
        String(p) => @Sql.csv(frags, prefix=p)
        _ => @Sql.csv(frags)
      }
      s(["SELECT ", " FROM t"], [part])
    }
    "literal" => s(["SELECT ", ""], [@Sql.literal(osql_str(expr, "sql"))])
    "unsafe" => {
      let params : Array[@Sql.SqlValue] = match osql_field(expr, "params") {
        Array(xs) => {
          let a : Array[@Sql.SqlValue] = []
          for x in xs {
            a.push(osql_value_from_json(x))
          }
          a
        }
        _ => []
      }
      @Sql.literal(osql_str(expr, "sql"), params~)
    }
    "rawIn" => {
      let vals : Array[@Sql.SqlValue] = match osql_field(expr, "values") {
        Array(xs) => xs.map(osql_value_from_json)
        _ => []
      }
      @Sql.literal(osql_str(expr, "prefix")) + @Sql.array_helper(vals)
    }
    "inColumnNot" => {
      let vals : Array[@Sql.SqlValue] = match osql_field(expr, "values") {
        Array(xs) => xs.map(osql_value_from_json)
        _ => []
      }
      s(["SELECT * FROM t WHERE ", " NOT ", ""], [
        @Sql.identifier(osql_str(expr, "column")),
        @Sql.in_column(osql_str(expr, "column"), vals),
      ])
    }
    "insertReturningFrag" => {
      let cols : Array[@Sql.Fragment] = osql_str_array(
        osql_field(expr, "returning"),
      ).map(c => @Sql.identifier(c))
      s(["INSERT INTO ", " ", ""], [
        @Sql.identifier(osql_str(expr, "table")),
        @Sql.insert(osql_rows_pairs(osql_field(expr, "rows"))).returning_fragment(
          @Sql.csv(cols),
        ),
      ])
    }
    "insertReturningFragParam" =>
      s(["INSERT INTO ", " ", ""], [
        @Sql.identifier(osql_str(expr, "table")),
        @Sql.insert(osql_rows_pairs(osql_field(expr, "rows"))).returning_fragment(
          s(["", " = ", ""], [
            @Sql.identifier(osql_str(expr, "returning")),
            @Sql.parameter(Int(1L)),
          ]),
        ),
      ])
    "updateReturning" => {
      let upd = osql_update(expr)
      s(["UPDATE ", " SET ", ""], [
        @Sql.identifier(osql_str(expr, "table")),
        upd.returning(osql_str(expr, "returning")),
      ])
    }
    "updateReturningFrag" => {
      let upd = osql_update(expr)
      let cols : Array[@Sql.Fragment] = osql_str_array(
        osql_field(expr, "returning"),
      ).map(c => @Sql.identifier(c))
      s(["UPDATE ", " SET ", ""], [
        @Sql.identifier(osql_str(expr, "table")),
        upd.returning_fragment(@Sql.csv(cols)),
      ])
    }
    "updateValuesReturning" =>
      s(["UPDATE ", " SET name = d.name FROM ", ""], [
        @Sql.identifier(osql_str(expr, "table")),
        @Sql.update_values(
          osql_rows_pairs(osql_field(expr, "rows")),
          osql_str(expr, "alias"),
        ).returning(osql_str(expr, "returning")),
      ])
    "nested" => {
      let inner = @Sql.and_([
        s(["", " > ", ""], [
          @Sql.identifier("userAge"),
          @Sql.parameter(osql_value_from_json(osql_field(expr, "minAge"))),
        ]),
        @Sql.or_([
          s(["", " = ", ""], [
            @Sql.identifier("isActive"),
            @Sql.parameter(Bool(true)),
          ]),
          s(["", " = ", ""], [
            @Sql.identifier("role"),
            @Sql.parameter(osql_value_from_json(osql_field(expr, "role"))),
          ]),
        ]),
      ])
      s(["SELECT ", " FROM ", " WHERE ", ""], [
        @Sql.csv([@Sql.identifier("userId"), @Sql.identifier("userName")]),
        @Sql.identifier("public.userAccounts"),
        inner,
      ])
    }
    "join" => {
      let sep = osql_str(expr, "sep")
      let add_parens = osql_bool(expr, "addParens", default=true)
      let fallback = osql_str(expr, "fallback")
      let j = @Sql.join(sep, add_parens~, fallback~)
      let frags : Array[@Sql.Fragment] = match osql_field(expr, "items") {
        Array(xs) => {
          let a : Array[@Sql.Fragment] = []
          for x in xs {
            a.push(
              s(["", " = ", ""], [
                @Sql.identifier(osql_str(x, "col")),
                @Sql.parameter(osql_value_from_json(osql_field(x, "val"))),
              ]),
            )
          }
          a
        }
        _ => []
      }
      s(["SELECT * FROM t WHERE ", ""], [j(frags)])
    }
    k => fail("sql oracle: unknown expr kind " + k)
  }
}

///|

///|
/// JSON-level replay of Effect defaultTransforms(...).array, which accepts
/// nested arrays, null and primitives (not only row objects). Row objects go
/// through DefaultTransforms::array, nested arrays recurse, other elements are
/// left as they are.
fn osql_transform_array(
  tr : @Sql.DefaultTransforms,
  val : Json,
  nested : Bool,
) -> Json raise {
  guard val is Array(xs) else { return val }
  let out : Array[Json] = []
  for x in xs {
    match x {
      Array(_) => out.push(osql_transform_array(tr, x, nested))
      Object(_) => {
        let row = @Sql.Row::from_pairs(osql_row_pairs(x))
        if nested {
          out.push(tr.array([row])[0].to_json())
        } else {
          // Non-nested: only the row's own keys are renamed.
          let flat = @Sql.default_transforms(osql_snake, nested=false)
          out.push(flat.array([row])[0].to_json())
        }
      }
      _ => out.push(x)
    }
  }
  Json::array(out)
}

///|

///|
/// Effect spanTarget/spanName over attributes that may hold non-string values:
/// the last value of a key wins, namespace/address/system must be non-empty
/// strings, and the port is interpolated with its string form.
fn osql_span_mixed(raw : Array[(String, Json)]) -> (String, String?) {
  fn attr(key : String) -> Json? {
    for i = raw.length() - 1; i >= 0; i = i - 1 {
      if raw[i].0 == key {
        return Some(raw[i].1)
      }
    }
    None
  }
  fn text(j : Json?) -> String? {
    match j {
      Some(String(v)) => Some(v)
      _ => None
    }
  }
  let target : String? = match text(attr("db.namespace")) {
    Some(ns) if ns != "" => Some(ns)
    _ =>
      match text(attr("server.address")) {
        Some(addr) if addr != "" =>
          match attr("server.port") {
            Some(String(p)) => Some(addr + ":" + p)
            Some(Number(n, ..)) =>
              Some(
                addr +
                ":" +
                (if n == n.floor() {
                  n.to_int64().to_string()
                } else {
                  n.to_string()
                }),
              )
            Some(p) => Some(addr + ":" + p.stringify())
            None => Some(addr)
          }
        _ => None
      }
  }
  let name = match target {
    Some(t) => t
    None =>
      match text(attr("db.system.name")) {
        Some(v) if v != "" => v
        _ => "sql.execute"
      }
  }
  (name, target)
}

///|
fn osql_run_statement(spec : Json) -> Json raise {
  match osql_str(spec, "op") {
    "compile" => {
      let compiler = osql_compiler(
        osql_str(spec, "dialect"),
        osql_bool(spec, "transform"),
      )
      let frag = osql_build_fragment(osql_field(spec, "expr"))
      let (query, params) = compiler.compile(
        frag,
        without_transform=osql_bool(spec, "withoutTransform"),
      )
      Json::object({
        "sql": Json::string(query),
        "params": Json::array(params.map(osql_value_to_json)),
      })
    }
    "defaultEscape" => {
      let esc = @Sql.default_escape(osql_str(spec, "char"))
      Json::object({ "escaped": Json::string(esc(osql_str(spec, "input"))) })
    }
    "defaultTransforms" => {
      let tr = @Sql.default_transforms(
        osql_snake,
        nested=osql_bool(spec, "nested", default=true),
      )
      let val = osql_field(spec, "value")
      let out : Json = match osql_str(spec, "target") {
        "object" =>
          match val {
            Object(m) => tr.object(m)
            _ => fail("sql oracle: expected object")
          }
        "array" =>
          match val {
            Array(_) =>
              osql_transform_array(
                tr,
                val,
                osql_bool(spec, "nested", default=true),
              )
            _ => fail("sql oracle: expected array")
          }
        "value" => tr.value(val)
        t => fail("sql oracle: unknown transform target " + t)
      }
      Json::object({ "out": out })
    }
    "span" => {
      // MoonBit span attributes are Array[(String, String)]; replay the string
      // ones with the library functions, and only emulate Effect's handling of
      // non-string values (server.port is interpolated, other keys must be
      // non-empty strings) when a case carries one.
      let raw : Array[(String, Json)] = match osql_field(spec, "attrs") {
        Array(xs) => {
          let a : Array[(String, Json)] = []
          for x in xs {
            if x is Array([String(k), v]) {
              a.push((k, v))
            }
          }
          a
        }
        _ => []
      }
      if raw.iter().all(p => p.1 is String(_)) {
        let attrs : Array[(String, String)] = raw.map(p => {
          match p.1 {
            String(v) => (p.0, v)
            _ => (p.0, "")
          }
        })
        let target = match @Sql.span_target(attrs) {
          Some(t) => Json::string(t)
          None => Json::null()
        }
        Json::object({
          "name": Json::string(@Sql.span_name(attrs)),
          "target": target,
        })
      } else {
        let (name, target) = osql_span_mixed(raw)
        Json::object({
          "name": Json::string(name),
          "target": match target {
            Some(t) => Json::string(t)
            None => Json::null()
          },
        })
      }
    }
    "primitiveKind" => {
      let kind = osql_str(spec, "kind")
      let v : @Sql.SqlValue = if kind == "bigint" {
        Numeric(osql_str(spec, "value"))
      } else if kind == "date" {
        Date(0)
      } else if kind == "undefined" {
        Null
      } else if kind == "int8array" {
        Bytes(b"")
      } else if kind == "bytes" {
        match osql_field(spec, "value") {
          Array(xs) => {
            let bs = FixedArray::make(xs.length(), b'\x00')
            for i = 0; i < xs.length(); i = i + 1 {
              bs[i] = osql_int(xs[i]).to_byte()
            }
            Bytes(Bytes::from_array(bs))
          }
          _ => Bytes(b"")
        }
      } else {
        osql_value_from_json(osql_field(spec, "value"))
      }
      Json::object({ "kind": Json::string(@Sql.primitive_kind(v)) })
    }
    o => fail("sql oracle: unknown statement op " + o)
  }
}

///|
fn osql_run_sql_error(spec : Json) -> Json raise {
  match osql_str(spec, "op") {
    "reason" => {
      let tag = osql_str(spec, "tag")
      let msg : String? = match osql_field(spec, "message") {
        String(s) => Some(s)
        _ => None
      }
      let op : String? = match osql_field(spec, "operation") {
        String(s) => Some(s)
        _ => None
      }
      let info = @Sql.SqlErrorInfo::make(message?=msg, operation?=op)
      let reason : @Sql.SqlErrorReason = match tag {
        "ConnectionError" => ConnectionError(info)
        "AuthenticationError" => AuthenticationError(info)
        "AuthorizationError" => AuthorizationError(info)
        "SqlSyntaxError" => SqlSyntaxError(info)
        "UniqueViolation" => {
          let c = match osql_field(spec, "constraint") {
            String(s) => s
            _ => "unknown"
          }
          UniqueViolation(info, constraint=c)
        }
        "ConstraintError" => ConstraintError(info)
        "DeadlockError" => DeadlockError(info)
        "SerializationError" => SerializationError(info)
        "LockTimeoutError" => LockTimeoutError(info)
        "StatementTimeoutError" => StatementTimeoutError(info)
        "UnknownError" => UnknownError(info)
        _ => fail("sql oracle: unknown reason tag " + tag)
      }
      let err = @Sql.SqlError::make(reason)
      let m : Map[String, Json] = {
        "tag": Json::string(reason.tag()),
        "isRetryable": Json::boolean(err.is_retryable()),
        "reasonRetryable": Json::boolean(reason.is_retryable()),
        "message": Json::string(err.message()),
        "reasonMessage": Json::string(reason.message()),
      }
      if reason is UniqueViolation(_, constraint~) {
        m["constraint"] = Json::string(constraint)
      }
      Json::object(m)
    }
    "classifySqlite" => {
      let code : String? = match osql_field(spec, "code") {
        String(s) => Some(s)
        _ => None
      }
      let message : String? = match osql_field(spec, "message") {
        String(s) => Some(s)
        _ => None
      }
      let operation : String? = match osql_field(spec, "operation") {
        String(s) => Some(s)
        _ => None
      }
      let numeric_code : Int32? = match osql_field(spec, "code") {
        Number(n, ..) => Some(n.to_int())
        _ =>
          match osql_field(spec, "errno") {
            Number(n, ..) => Some(n.to_int())
            _ => None
          }
      }
      let r = @Sql.classify_sqlite_error(
        code?,
        numeric_code?,
        message?,
        operation?,
      )
      let m : Map[String, Json] = {
        "tag": Json::string(r.tag()),
        "isRetryable": Json::boolean(r.is_retryable()),
      }
      if r is UniqueViolation(_, constraint~) {
        m["constraint"] = Json::string(constraint)
      }
      Json::object(m)
    }
    o => fail("sql oracle: unknown sqlError op " + o)
  }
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
    results[id] = match op {
      "schema" => osql_run_schema(input)
      "resolver" => osql_run_resolver(input)
      "statement" => osql_run_statement(input)
      "sqlError" => osql_run_sql_error(input)
      _ => fail("sql oracle: unknown op " + op)
    }
  }
  oracle_check("sql", oracle_sql_fixture, oracle_sql_allowlist, (op, input) => {
    for c in cases {
      if c is Object(o) &&
        o.get("op") == Some(Json::string(op)) &&
        o.get("in") == Some(input) &&
        o.get("id") is Some(String(id)) &&
        results.get(id) is Some(r) {
        return r
      }
    }
    fail("sql oracle: unknown input " + input.stringify())
  })
}
