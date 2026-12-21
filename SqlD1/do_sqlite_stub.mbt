///|
priv struct RawDoSqlite {
  _id : Int32
}

///|
fn raw_do_sqlite_take_bridge(id : Int32) -> RawDoSqlite {
  { _id: id, }
}

///|
fn raw_do_sqlite_is_valid(_sql : RawDoSqlite) -> Bool {
  false
}

///|
fn raw_do_sqlite_in_transaction(_sql : RawDoSqlite) -> Bool {
  false
}

///|
fn raw_do_sqlite_exec_sync(
  _storage_sql : RawDoSqlite,
  _sql : String,
  _params : Array[@Sql.SqlValue],
) -> @Sql.SqlResult raise @Sql.SqlError {
  raise d1_unsupported_error("DoSqliteClient", "exec_sync")
}

///|
fn[A] raw_do_sqlite_transaction_sync(
  _storage_sql : RawDoSqlite,
  _f : () -> A raise @Sql.SqlError,
) -> A raise @Sql.SqlError {
  raise d1_unsupported_error("DoSqliteClient", "transaction_sync")
}

///|
#warnings("-unused_async")
async fn raw_do_sqlite_execute(
  _storage_sql : RawDoSqlite,
  _sql : String,
  _params : Array[@Sql.SqlValue],
) -> @Concurrent.Outcome[@Sql.SqlResult, @Sql.SqlError] noraise {
  Failure(d1_unsupported_error("DoSqliteClient", "execute"))
}

///|
#warnings("-unused_async")
async fn raw_do_sqlite_tx_open(
  _storage_sql : RawDoSqlite,
  _depth : Int32,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  Failure(d1_unsupported_error("DoSqliteClient", "transaction"))
}

///|
#warnings("-unused_async")
async fn raw_do_sqlite_tx_close(
  _storage_sql : RawDoSqlite,
  _depth : Int32,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  Failure(d1_unsupported_error("DoSqliteClient", "transaction"))
}

///|
#warnings("-unused_async")
async fn raw_do_sqlite_tx_mark_rollback(
  _storage_sql : RawDoSqlite,
  _depth : Int32,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  Failure(d1_unsupported_error("DoSqliteClient", "transaction"))
}

///|
#warnings("-unused_async")
async fn raw_do_sqlite_tx_rollback_and_close(
  _storage_sql : RawDoSqlite,
  _depth : Int32,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  Failure(d1_unsupported_error("DoSqliteClient", "transaction"))
}
