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

///|
#warnings("-unused_async")
async fn raw_do_sqlite_execute(
  _storage_sql : RawDoSqlite,
  _sql : String,
  _params : Array[@Sql.SqlValue],
) -> @Concurrent.Outcome[@Sql.SqlResult, @Sql.SqlError] noraise {
  Failure(d1_unsupported_error("DoSqliteClient", "execute"))
}
