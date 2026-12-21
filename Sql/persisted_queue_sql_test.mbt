///|
async test "PersistedQueueSql: migrations_sql runs 0001..0002 on sqlite and 0001..0003 on pg" {
  let sqlite_drv = migrations_driver(Sqlite, None)
  let sqlite_ran = ok(
    @Sql.Migrator::make().run(
      sqlite_drv.client(),
      loader=@Sql.PersistedQueueSql::migrations_sql(
        sqlite_drv.client(),
        table_name="jobs_q",
      ),
      table="jobs_q_migrations",
    ),
  )
  assert_eq(sqlite_ran, [(1, "create_table"), (2, "upgrade_schema")])
  let pg_drv = @Sql.RecordingDriver::new(dialect=Pg, handler=st => {
    if st.sql.has_prefix("SELECT 1 AS found") {
      {
        command: "SELECT",
        rows_affected: 1L,
        columns: [],
        rows: @Sql.rows_of(["found"], [[Int(1)]]),
      }
    } else if st.sql.has_prefix("SELECT pg_get_serial_sequence") {
      {
        command: "SELECT",
        rows_affected: 1L,
        columns: [],
        rows: @Sql.rows_of(["sequence"], [
          [Text("public.effect_queue_sequence_seq")],
        ]),
      }
    } else {
      @Sql.SqlResult::empty()
    }
  })
  let pg_ran = ok(
    @Sql.Migrator::make().run(
      pg_drv.client(),
      loader=@Sql.PersistedQueueSql::migrations_sql(pg_drv.client()),
      table="effect_queue_migrations",
    ),
  )
  assert_eq(pg_ran, [
    (1, "create_table"),
    (2, "upgrade_schema"),
    (3, "widen_sequence"),
  ])
  assert_true(
    pg_drv
    .sql_log()
    .iter()
    .any(s => {
      s.contains("ALTER SEQUENCE public.effect_queue_sequence_seq AS bigint")
    }),
  )
}

///|
async test "PersistedQueueSql: layer_migrations_sql and layer_storage_sql separate migration from worker startup" {
  let drv = migrations_driver(Sqlite, None)
  let migrate_layer = @Sql.PersistedQueueSql::layer_migrations_sql(
    table_name="q_sep",
  ).provide(@Sql.SqlClient::layer(drv.client()))
  let (mig_out, _) = @Layer.with_layer(migrate_layer, fn(_ctx) { Success(()) })
  assert_eq(mig_out, Success(()))
  assert_true(drv.sql_log().iter().any(s => s.contains("\"q_sep_migrations\"")))
  let before_worker = drv.sql_log().length()
  let worker_layer = @Sql.PersistedQueueSql::layer_storage_sql(
    table_name="q_sep",
  ).provide(@Sql.SqlClient::layer(drv.client()))
  let (worker_out, _) = @Layer.with_layer(worker_layer, ctx => {
    assert_true(ctx.has(@Persistence.PersistedQueueFactory::tag()))
    Success(())
  })
  assert_eq(worker_out, Success(()))
  // Worker startup ran ZERO migration SQL statements
  assert_eq(drv.sql_log().length(), before_worker)
}

///|
async test "PersistedQueueSql: make_storage_sql queues run the SQL store statements" {
  let claimed : Ref[Bool] = { val: false, }
  let drv = @Sql.RecordingDriver::new(dialect=Pg, handler=st => {
    if st.sql.has_prefix("WITH cte AS") && !claimed.val {
      claimed.val = true
      {
        command: "SELECT",
        rows_affected: 1L,
        columns: [],
        rows: @Sql.rows_of(["sequence", "id", "element", "attempts"], [
          [Int(3L), Text("job-1"), Text("hello"), Int(1L)],
        ]),
      }
    } else {
      @Sql.SqlResult::empty()
    }
  })
  let factory = @Sql.PersistedQueueSql::make_storage_sql(
    drv.client(),
    table_name="jobs",
  )
  guard factory.open(name="mail", encode=(s : String) => s, decode=s => Ok(s))
    is Success(q) else {
    fail("open failed")
  }
  guard q.offer("hello", id="job-1") is Success("job-1") else {
    fail("offer failed")
  }
  let got : @Concurrent.Outcome[String?, String] = q.take(
    fn(s, r) { Success("\{s}#\{r.attempts}") },
    on_store_error=e => "\{e}",
  )
  assert_eq(got, Success(Some("hello#1")))
  let log = drv.sql_log()
  assert_true(log[0].has_prefix("INSERT INTO \"jobs\""))
  assert_true(log[0].contains("ON CONFLICT (id, queue_name) DO NOTHING"))
  assert_true(log[1].has_prefix("WITH cte AS"))
  assert_true(
    log[2].contains(
      "state = 'completed' WHERE sequence = $1 AND acquired_by = '",
    ),
  )
  assert_eq(log.length(), 3)
}

///|
async test "PersistedQueueSql on mssql escapes single quotes in index name literals" {
  let mssql_drv = migrations_driver(Mssql, None)
  let ran = ok(
    @Sql.Migrator::make().run(
      mssql_drv.client(),
      loader=@Sql.PersistedQueueSql::migrations_sql(
        mssql_drv.client(),
        table_name="it's_q",
      ),
      table="it's_q_migrations",
    ),
  )
  assert_eq(ran, [(1, "create_table"), (2, "upgrade_schema")])
  let log = mssql_drv.sql_log()
  assert_true(log.iter().any(s => s.contains("N'idx_it''s_q_id'")))
  assert_true(log.iter().any(s => s.contains("N'idx_it''s_q_take'")))
  assert_true(log.iter().any(s => s.contains("N'idx_it''s_q_update'")))
}
