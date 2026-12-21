///|
test "SqlD1 config and compiler defaults" {
  let cfg = @SqlD1.D1Config::make(database_name="MAIN_DB", span_attributes=[
    ("env", "prod"),
  ])
  assert_eq(cfg.database_name, "MAIN_DB")
  assert_eq(cfg.span_attributes.length(), 1)
  let handle = @SqlD1.D1Handle::from_handle_id(999999)
  let client = @SqlD1.D1Client::make(handle, config=cfg)
  assert_eq(client.sql().driver(), "cloudflare-d1")
  assert_eq(client.in_transaction(), false)
  let do_cfg = @SqlD1.DoSqliteConfig::make(database_name="ROOM_DO")
  assert_eq(do_cfg.database_name, "ROOM_DO")
  let do_client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(999998),
    config=do_cfg,
  )
  assert_eq(do_client.sql().driver(), "cloudflare-do-sqlite")
  assert_eq(do_client.in_transaction(), false)
  assert_true(client.connection().is_open() == false)
  assert_true(do_client.connection().is_open() == false)
}

///|
async test "SqlD1 invalid handle returns explicit SqlError" {
  let client = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(999997))
  let out = client.sql().unsafe_("SELECT 1").raw()
  match out {
    Failure(e) | FailureWithCleanup(e, _) =>
      assert_true(e.message().length() > 0)
    Success(_) | Interrupted(_) | InterruptedWithCleanup(_, _) | Defect(_) =>
      assert_true(false)
  }
}

///|
async test "SqlD1 with_transaction surfaces D1 tx_disabled_msg and explicit DO error on invalid handle" {
  let d1_client = @SqlD1.D1Client::make(@SqlD1.D1Handle::from_handle_id(999996))
  let d1_out : @Concurrent.Outcome[Int32, @Sql.SqlError] = d1_client
    .sql()
    .with_transaction(_ => Success(1))
  match d1_out {
    Failure(e) | FailureWithCleanup(e, _) =>
      assert_true(
        e.message().contains("Cloudflare D1 forbids SQL BEGIN/COMMIT"),
      )
    _ => fail("expected Failure with D1 tx_disabled_msg")
  }
  let do_client = @SqlD1.DoSqliteClient::make(
    @SqlD1.DoSqliteHandle::from_handle_id(999995),
  )
  let do_out : @Concurrent.Outcome[Int32, @Sql.SqlError] = do_client.with_transaction(_ => {
      Success(1)
    },
  )
  match do_out {
    Failure(e) | FailureWithCleanup(e, _) =>
      assert_true(
        e.message().contains("requires target=js") ||
        e.message().contains("Transactions require Durable Object storage"),
      )
    _ => fail("expected Failure on invalid DO SQLite handle")
  }
  let lifted_out : @Concurrent.Outcome[Int32, String] = do_client.with_transaction_lift(
    _ => Success(1),
    lift=e => e.message(),
  )
  match lifted_out {
    Failure(msg) | FailureWithCleanup(msg, _) =>
      assert_true(
        msg.contains("requires target=js") ||
        msg.contains("Transactions require Durable Object storage"),
      )
    _ => fail("expected lifted Failure on invalid DO SQLite handle")
  }
}
