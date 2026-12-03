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
async test "SqlModel repository CRUD compiles parameterized statements" {
  let driver = users_driver()
  let sql = driver.client()
  let repo = @Sql.make_repository(
    sql,
    model=user_schema(),
    insert_schema=new_user_schema(),
    update_schema=user_schema(),
    id_schema=@Schema.Schema::int(),
    table_name="users",
    id_column="id",
  )
  assert_eq(ok(repo.insert({ name: "zed", })), { id: 100, name: "zed", })
  assert_eq(ok(repo.find_by_id(1)), { id: 1, name: "ann", })
  assert_true(repo.find_by_id(7) is Failure(NoSuchElement))
  assert_eq(ok(repo.update({ id: 1, name: "ann", })), { id: 1, name: "ann", })
  ok(repo.update_void({ id: 1, name: "bo", }))
  ok(repo.insert_void({ name: "x", }))
  ok(repo.delete(1))
  assert_eq(driver.statements().map(s => s.to_string()), [
    "#1 insert into \"users\" (\"name\") VALUES ($1) RETURNING * [\"zed\"]", "#1 select * from \"users\" where \"id\" = $1 [1]",
    "#1 select * from \"users\" where \"id\" = $1 [7]", "#1 update \"users\" set \"name\" = $1 where \"id\" = $2 returning * [\"ann\",1]",
    "#1 update \"users\" set \"name\" = $1 where \"id\" = $2 [\"bo\",1]", "#1 insert into \"users\" (\"name\") VALUES ($1) [\"x\"]",
    "#1 delete from \"users\" where \"id\" = $1 [1]",
  ])
}

///|
async test "SqlModel soft delete and resolvers" {
  let driver = users_driver()
  let sql = driver.client()
  let repo = @Sql.make_repository(
    sql,
    model=user_schema(),
    insert_schema=new_user_schema(),
    update_schema=user_schema(),
    id_schema=@Schema.Schema::int(),
    table_name="users",
    id_column="id",
    soft_delete_column="deleted_at",
  )
  ok(repo.delete(1))
  let _ = repo.find_by_id(1)
  let resolvers = @Sql.make_resolvers(
    sql,
    model=user_schema(),
    insert_schema=new_user_schema(),
    id_schema=@Schema.Schema::int(),
    id_of=u => u.id,
    table_name="users",
    id_column="id",
    soft_delete_column="deleted_at",
  )
  let found = resolvers.find_by_id.request_all([1, 3])
  assert_true(found.iter().all(e => e.is_success()))
  let inserted = resolvers.insert.request_all([{ name: "p", }, { name: "q", }])
  assert_eq(inserted.map(e => e.value_option()), [
    Some({ id: 100, name: "p", }),
    Some({ id: 101, name: "q", }),
  ])
  assert_eq(driver.sql_log(), [
    "update \"users\" set \"deleted_at\" = CURRENT_TIMESTAMP where (\"id\" = $1 AND \"deleted_at\" is null)",
    "select * from \"users\" where (\"id\" = $1 AND \"deleted_at\" is null)", "select * from \"users\" where (\"id\" IN ($1,$2) AND \"deleted_at\" is null)",
    "insert into \"users\" (\"name\") VALUES ($1),($2) RETURNING *",
  ])
}
