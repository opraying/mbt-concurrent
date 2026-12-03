///|
#derive(Eq, Hash, @debug.Debug)
struct User {
  id : Int32
  name : String
}

///|
#derive(Eq, Hash, @debug.Debug)
struct NewUser {
  name : String
}

///|
fn user_schema() -> @Schema.Schema[User] {
  @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=(id, name) => { id, name, },
    deconstruct=u => (u.id, u.name),
  )
}

///|
fn new_user_schema() -> @Schema.Schema[NewUser] {
  @Schema.Schema::struct1(
    @Schema.Field::required("name", @Schema.Schema::string()),
    build=name => { name, },
    deconstruct=u => u.name,
  )
}

///|
fn users_result(rows : Array[(Int32, String)]) -> @Sql.SqlResult {
  {
    command: "SELECT",
    rows_affected: rows.length().to_int64(),
    columns: [],
    rows: @Sql.rows_of(
      ["id", "name"],
      rows.map(r => [@Sql.SqlValue::Int(r.0.to_int64()), Text(r.1)]),
    ),
  }
}

///|
fn users_driver() -> @Sql.RecordingDriver {
  @Sql.RecordingDriver::new(handler=st => {
    if st.sql.has_prefix("select") ||
      st.sql.has_prefix("insert") ||
      st.sql.has_prefix("update") {
      // Echo back one row per bound id/name, or a fixed table for IN lookups.
      if st.sql.contains(" IN ") {
        users_result([(1, "ann"), (3, "cy")])
      } else if st.sql.has_prefix("insert") {
        let names : Array[(Int32, String)] = []
        for i, p in st.params {
          if p is Text(n) {
            names.push((100 + i, n))
          }
        }
        users_result(names)
      } else if st.params is [Int(7), ..] || st.params is [.., Int(7)] {
        users_result([])
      } else {
        users_result([(1, "ann")])
      }
    } else {
      @Sql.SqlResult::empty()
    }
  })
}

///|
async test "SqlSchema find_all / find_one / find_one_option / find_non_empty / void" {
  let driver = users_driver()
  let sql = driver.client()
  let by_id = (j : Json) => {
    sql
    .sql(["select * from users where id = ", ""], [@Sql.SqlValue::from_json(j)])
    .execute()
  }
  let all = @Sql.find_all(
    request=@Schema.Schema::int(),
    result=user_schema(),
    execute=by_id,
  )
  assert_eq(ok(all(1)), [{ id: 1, name: "ann", }])
  assert_eq(ok(all(7)), [])
  let one = @Sql.find_one(
    request=@Schema.Schema::int(),
    result=user_schema(),
    execute=by_id,
  )
  assert_eq(ok(one(1)), { id: 1, name: "ann", })
  assert_true(one(7) is Failure(NoSuchElement))
  let opt = @Sql.find_one_option(
    request=@Schema.Schema::int(),
    result=user_schema(),
    execute=by_id,
  )
  assert_eq(ok(opt(7)), None)
  let non_empty = @Sql.find_non_empty(
    request=@Schema.Schema::int(),
    result=user_schema(),
    execute=by_id,
  )
  assert_true(non_empty(7) is Failure(NoSuchElement))
  let v = @Sql.void_(request=@Schema.Schema::int(), execute=by_id)
  assert_eq(ok(v(1)), ())
  // A row that does not match the result schema is a Schema failure.
  let bad = @Sql.find_all(
    request=@Schema.Schema::int(),
    result=@Schema.Schema::int(),
    execute=by_id,
  )
  assert_true(bad(1) is Failure(Schema(_)))
  inspect(driver.sql_log().length(), content="8")
}

///|
async test "SqlSchema propagates SqlError" {
  let driver = @Sql.RecordingDriver::new(handler=_ => {
    raise @Sql.SqlError::unknown("db down")
  })
  let sql = driver.client()
  let all = @Sql.find_all(request=@Schema.Schema::int(), result=user_schema(), execute=_ => {
    sql.unsafe_("select 1").execute()
  })
  match all(1) {
    Failure(Sql(e)) => inspect(e.message(), content="db down")
    _ => fail("expected Sql failure")
  }
}

///|
async test "SqlResolver.find_by_id batches concurrent lookups into one IN query" {
  let driver = users_driver()
  let sql = driver.client()
  let resolver = @Sql.find_by_id(
    id=@Schema.Schema::int(),
    result=user_schema(),
    result_id=(u, _) => u.id,
    execute=ids => {
      sql
      .sql(["select * from users where ", ""], [
        @Sql.in_column("id", ids.map(@Sql.SqlValue::from_json)),
      ])
      .execute()
    },
  )
  let exits = resolver.request_all([1, 2, 3, 1])
  assert_eq(exits.map(e => e.value_option()), [
    Some({ id: 1, name: "ann", }),
    None,
    Some({ id: 3, name: "cy", }),
    Some({ id: 1, name: "ann", }),
  ])
  assert_true(exits[1].to_outcome() is Failure(NoSuchElement))
  assert_eq(driver.statements().map(s => s.to_string()), [
    "#1 select * from users where \"id\" IN ($1,$2,$3) [1,2,3]",
  ])
  // request() resolves a single payload.
  assert_eq(ok(@Sql.request(3, resolver)), { id: 3, name: "cy", })
}

///|
async test "SqlResolver.ordered, grouped and void_resolver" {
  let driver = users_driver()
  let sql = driver.client()
  let ordered = @Sql.ordered(request=new_user_schema(), result=user_schema(), execute=inputs => {
    sql
    .statement(
      @Sql.literal("insert into users ") +
      @Sql.insert(inputs.map(@Sql.record_from_json)).returning("*"),
    )
    .execute()
  })
  let exits = ordered.request_all([{ name: "a", }, { name: "b", }])
  assert_eq(exits.map(e => e.value_option()), [
    Some({ id: 100, name: "a", }),
    Some({ id: 101, name: "b", }),
  ])
  // A row-count mismatch fails every request of the batch.
  let short = @Sql.ordered(
    request=@Schema.Schema::int(),
    result=user_schema(),
    execute=_ => Success([]),
  )
  let bad = short.request_all([1, 2])
  assert_true(
    bad[0].to_outcome() is Failure(ResultLengthMismatch(expected=2, actual=0)),
  )
  let grouped = @Sql.grouped(
    request=@Schema.Schema::int(),
    request_group_key=k => k,
    result=user_schema(),
    result_group_key=(u, _) => u.id,
    execute=_ => sql.unsafe_("select * from users where x IN (1)").execute(),
  )
  let g = grouped.request_all([1, 2])
  assert_eq(g[0].value_option(), Some([{ id: 1, name: "ann", }]))
  assert_true(g[1].to_outcome() is Failure(NoSuchElement))
  let writes = @Sql.void_resolver(request=@Schema.Schema::int(), execute=ids => {
    sql
    .statement(
      @Sql.literal("delete from users where ") +
      @Sql.in_column("id", ids.map(@Sql.SqlValue::from_json)),
    )
    .execute()
  })
  let w = writes.request_all([5, 6])
  assert_true(w.iter().all(e => e.is_success()))
  assert_eq(
    driver.sql_log().last(),
    Some("delete from users where \"id\" IN ($1,$2)"),
  )
}

///|
fn user_model_id() -> @Schema.VariantField[Int32] {
  @Schema.Model::field("id", [
    ("select", @Schema.Schema::int()),
    ("update", @Schema.Schema::int()),
    ("json", @Schema.Schema::int()),
  ])
}

///|
fn user_model_name() -> @Schema.VariantField[String] {
  @Schema.VariantField::new("name", @Schema.Schema::string())
}

///|
async test "SqlModel repository CRUD compiles parameterized statements" {
  let driver = users_driver()
  let sql = driver.client()
  let id = user_model_id()
  let name = user_model_name()
  let model = @Schema.Model::class_("User").add(id).add(name)
  let repo = @Sql.make_repository(sql, model, id~, table_name="users")
  let user = (i : Int32, n : String) => {
    @Schema.Record::new().set(id, i).set(name, n)
  }
  let inserted = ok(repo.insert(@Schema.Record::new().set(name, "zed")))
  assert_true(inserted == user(100, "zed"))
  assert_true(ok(repo.find_by_id(1)) == user(1, "ann"))
  assert_true(repo.find_by_id(7) is Failure(NoSuchElement))
  assert_true(ok(repo.update(user(1, "ann"))) == user(1, "ann"))
  ok(repo.update_void(user(1, "bo")))
  ok(repo.insert_void(@Schema.Record::new().set(name, "x")))
  ok(repo.delete(1))
  // insert encodes the insert variant: an id set on the value is not written.
  ok(repo.insert_void(user(5, "y")))
  // update encodes the update variant: a missing id fails before any statement.
  assert_true(
    repo.update_void(@Schema.Record::new().set(name, "z")) is Failure(_),
  )
  assert_eq(driver.statements().map(s => s.to_string()), [
    "#1 insert into \"users\" (\"name\") VALUES ($1) RETURNING * [\"zed\"]", "#1 select * from \"users\" where \"id\" = $1 [1]",
    "#1 select * from \"users\" where \"id\" = $1 [7]", "#1 update \"users\" set \"name\" = $1 where \"id\" = $2 returning * [\"ann\",1]",
    "#1 update \"users\" set \"name\" = $1 where \"id\" = $2 [\"bo\",1]", "#1 insert into \"users\" (\"name\") VALUES ($1) [\"x\"]",
    "#1 delete from \"users\" where \"id\" = $1 [1]", "#1 insert into \"users\" (\"name\") VALUES ($1) [\"y\"]",
  ])
}

///|
async test "SqlModel insert fills model defaults from the injected clock" {
  let driver = users_driver()
  let sql = driver.client()
  let clock = @Concurrent.TestClock::new(start_ms=1_704_067_200_000L)
  let id = user_model_id()
  let name = user_model_name()
  let created = @Schema.Model::date_time_insert(
    "created_at",
    clock=clock.as_clock(),
  )
  let updated = @Schema.Model::date_time_update(
    "updated_at",
    clock=clock.as_clock(),
  )
  let model = @Schema.Model::class_("User")
    .add(id)
    .add(name)
    .add(created)
    .add(updated)
  let repo = @Sql.make_repository(sql, model, id~, table_name="users")
  ok(repo.insert_void(@Schema.Record::new().set(name, "ann")))
  ignore(clock.adjust(60_000L))
  ok(repo.update_void(@Schema.Record::new().set(id, 1).set(name, "bo")))
  assert_eq(driver.statements().map(s => s.to_string()), [
    "#1 insert into \"users\" (\"name\",\"created_at\",\"updated_at\") VALUES ($1,$2,$3) [\"ann\",\"2024-01-01T00:00:00.000Z\",\"2024-01-01T00:00:00.000Z\"]",
    "#1 update \"users\" set \"name\" = $1, \"updated_at\" = $2 where \"id\" = $3 [\"bo\",\"2024-01-01T00:01:00.000Z\",1]",
  ])
}

///|
async test "SqlModel soft delete and resolvers" {
  let driver = users_driver()
  let sql = driver.client()
  let id = user_model_id()
  let name = user_model_name()
  let model = @Schema.Model::class_("User").add(id).add(name)
  let repo = @Sql.make_repository(
    sql,
    model,
    id~,
    table_name="users",
    soft_delete_column="deleted_at",
  )
  ok(repo.delete(1))
  let _ = repo.find_by_id(1)
  let resolvers = @Sql.make_resolvers(
    sql,
    model,
    id~,
    table_name="users",
    soft_delete_column="deleted_at",
  )
  let found = resolvers.find_by_id.request_all([1, 3])
  assert_eq(found.map(e => e.value_option().map(r => r.get(name))), [
    Some(Some("ann")),
    Some(Some("cy")),
  ])
  let inserted = resolvers.insert.request_all([
    @Schema.Record::new().set(name, "p"),
    @Schema.Record::new().set(name, "q"),
  ])
  assert_eq(inserted.map(e => e.value_option().map(r => r.get(id))), [
    Some(Some(100)),
    Some(Some(101)),
  ])
  assert_eq(driver.sql_log(), [
    "update \"users\" set \"deleted_at\" = CURRENT_TIMESTAMP where (\"id\" = $1 AND \"deleted_at\" is null)",
    "select * from \"users\" where (\"id\" = $1 AND \"deleted_at\" is null)", "select * from \"users\" where (\"id\" IN ($1,$2) AND \"deleted_at\" is null)",
    "insert into \"users\" (\"name\") VALUES ($1),($2) RETURNING *",
  ])
}
