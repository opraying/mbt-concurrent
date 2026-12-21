///|
fn migrations_driver(
  dialect : @Sql.Dialect,
  latest : Int32?,
  table_exists~ : Bool = true,
) -> @Sql.RecordingDriver {
  @Sql.RecordingDriver::new(dialect~, handler=st => {
    if st.sql.has_prefix("SELECT migration_id") {
      match latest {
        Some(id) =>
          {
            command: "SELECT",
            rows_affected: 1L,
            columns: [],
            rows: @Sql.rows_of(["migration_id", "name", "created_at"], [
              [Int(id.to_int64()), Text("init"), Null],
            ]),
          }
        None => @Sql.SqlResult::empty(command="SELECT")
      }
    } else if st.sql.has_prefix("SELECT 1 AS found") && table_exists {
      {
        command: "SELECT",
        rows_affected: 1L,
        columns: [],
        rows: @Sql.rows_of(["found"], [[Int(1)]]),
      }
    } else if st.sql.contains("FAIL") {
      raise @Sql.SqlError::unknown("syntax error at FAIL")
    } else {
      @Sql.SqlResult::empty()
    }
  })
}

///|
fn step(sql_text : String) -> @Sql.MigrationRun {
  client => client.unsafe_(sql_text).execute().map(_ => ())
}

///|
async test "Migrator runs pending migrations in id order inside one transaction" {
  let driver = migrations_driver(Sqlite, Some(1))
  let loader = @Sql.from_record([
    ("0003_third", step("CREATE c")),
    ("0001_init", step("CREATE a")),
    ("0002_second", step("CREATE b")),
    ("not_a_migration", step("NEVER")),
  ])
  let ran = ok(@Sql.Migrator::make().run(driver.client(), loader~))
  assert_eq(ran, [(2, "second"), (3, "third")])
  let log = driver.sql_log()
  assert_true(
    log[0].has_prefix("CREATE TABLE IF NOT EXISTS \"effect_sql_migrations\""),
  )
  assert_eq(log[1:].to_owned(), [
    "BEGIN", "SELECT migration_id, name, created_at FROM \"effect_sql_migrations\" ORDER BY migration_id DESC",
    "INSERT INTO \"effect_sql_migrations\" (\"migration_id\",\"name\") VALUES (?,?),(?,?)",
    "CREATE b", "CREATE c", "COMMIT",
  ])
}

///|
async test "Migrator on pg checks the table, locks it, and fails a broken migration with rollback" {
  let driver = migrations_driver(Pg, None, table_exists=false)
  let loader = @Sql.from_record([
    ("1_ok", step("CREATE a")),
    ("2_bad", step("FAIL here")),
  ])
  let res = @Sql.Migrator::make().run(driver.client(), loader~, table="mig")
  match res {
    Failure(MigrationError(kind=Failed, message~, cause~)) => {
      assert_eq(message, "Migration \"2_bad\" failed")
      assert_eq(cause, Some("syntax error at FAIL"))
    }
    _ => fail("expected a Failed migration error")
  }
  let log = driver.sql_log()
  assert_eq(log[0], "SELECT 1 AS found WHERE to_regclass($1) IS NOT NULL")
  assert_true(log[1].has_prefix("CREATE TABLE \"mig\""))
  assert_eq(log[2:].to_owned(), [
    "BEGIN", "LOCK TABLE \"mig\" IN ACCESS EXCLUSIVE MODE", "SELECT migration_id, name, created_at FROM \"mig\" ORDER BY migration_id DESC",
    "INSERT INTO \"mig\" (\"migration_id\",\"name\") VALUES ($1,$2),($3,$4)", "CREATE a",
    "FAIL here", "ROLLBACK",
  ])
  assert_eq(driver.statements()[0].params, [Text("\"mig\"")])
}

///|
async test "Migrator reports duplicates, import errors, and treats a lock conflict as no-op" {
  let dup = @Sql.from_record([("1_a", step("A")), ("01_b", step("B"))])
  let driver = migrations_driver(Sqlite, None)
  assert_true(
    @Sql.Migrator::make().run(driver.client(), loader=dup)
    is Failure(MigrationError(kind=Duplicates, ..)),
  )
  let broken : @Sql.MigrationLoader = () => {
    Success([
      {
        id: 1,
        name: "x",
        load: () => {
          Failure(
            MigrationError(kind=ImportError, message="cannot load", cause=None),
          )
        },
      },
    ])
  }
  assert_true(
    @Sql.Migrator::make().run(driver.client(), loader=broken)
    is Failure(MigrationError(kind=ImportError, ..)),
  )
  // Another migrator inserted the same ids first: no migrations, no error.
  let racing = @Sql.RecordingDriver::new(dialect=Sqlite, handler=st => {
    if st.sql.has_prefix("INSERT") {
      raise @Sql.SqlError::make(
        UniqueViolation(@Sql.SqlErrorInfo::make(code="23505"), constraint="pk"),
      )
    }
    @Sql.SqlResult::empty()
  })
  assert_eq(
    ok(
      @Sql.Migrator::make().run(
        racing.client(),
        loader=@Sql.from_record([("1_a", step("A"))]),
      ),
    ),
    [],
  )
  // Up to date: nothing runs, nothing is inserted.
  let current = migrations_driver(Sqlite, Some(5))
  assert_eq(
    ok(
      @Sql.Migrator::make().run(
        current.client(),
        loader=@Sql.from_record([("5_a", step("A"))]),
      ),
    ),
    [],
  )
  assert_false(current.sql_log().iter().any(s => s.has_prefix("INSERT")))
}

///|
async test "from_file_system loads NNNN_name.sql files and dump_schema runs after migrating" {
  let fs = @Platform.FileSystem::memory()
  ignore(fs.make_directory("/migrations", recursive=true))
  ignore(
    fs.write_file_string(
      "/migrations/0002_add_email.sql", "ALTER TABLE users ADD email text",
    ),
  )
  ignore(
    fs.write_file_string(
      "/migrations/0001_users.sql", "CREATE TABLE users (id int)",
    ),
  )
  ignore(fs.write_file_string("/migrations/README.md", "ignored"))
  ignore(fs.write_file_string("/migrations/0003_x.down.sql", "ignored"))
  let driver = migrations_driver(Sqlite, None)
  let dumped : Array[String] = []
  let migrator = @Sql.Migrator::make(dump_schema=(_, path, table) => {
    dumped.push(path + " " + table)
    Success(())
  })
  let ran = ok(
    migrator.run(
      driver.client(),
      loader=@Sql.from_file_system(fs, "/migrations"),
      schema_directory="/out",
    ),
  )
  assert_eq(ran, [(1, "users"), (2, "add_email")])
  assert_eq(dumped, ["/out/_schema.sql effect_sql_migrations"])
  let migration_sql = driver
    .statements()
    .filter(s => !s.prepared)
    .map(s => s.sql)
  assert_eq(migration_sql, [
    "BEGIN", "CREATE TABLE users (id int)", "ALTER TABLE users ADD email text", "COMMIT",
  ])
  // A missing directory is a Failed error.
  assert_true(
    @Sql.from_file_system(fs, "/nope")()
    is Failure(MigrationError(kind=Failed, ..)),
  )
}

///|
async test "Migrator on mssql escapes single quotes in table name" {
  let driver = migrations_driver(Mssql, None)
  let loader = @Sql.from_record([("0001_init", step("CREATE a"))])
  let ran = ok(
    @Sql.Migrator::make().run(driver.client(), loader~, table="it's_mig"),
  )
  assert_eq(ran, [(1, "init")])
  let ddl = driver.sql_log()[0]
  assert_true(ddl.contains("IF OBJECT_ID(N'it''s_mig', N'U') IS NULL"))
}
