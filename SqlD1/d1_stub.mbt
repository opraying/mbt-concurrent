///|
priv struct RawD1 {
  _id : Int32
}

///|
fn raw_d1_take_bridge(id : Int32) -> RawD1 {
  { _id: id, }
}

///|
fn raw_d1_from_global(_binding_name : String) -> RawD1? {
  None
}

///|
fn raw_d1_is_valid(_db : RawD1) -> Bool {
  false
}

///|

///|
#warnings("-unused_async")
async fn raw_d1_execute(
  _db : RawD1,
  _sql : String,
  _params : Array[@Sql.SqlValue],
) -> @Concurrent.Outcome[@Sql.SqlResult, @Sql.SqlError] noraise {
  Failure(d1_unsupported_error("D1Client", "execute"))
}

///|
#warnings("-unused_async")
async fn raw_d1_execute_batch(
  _db : RawD1,
  _stmts : Array[(String, Array[@Sql.SqlValue])],
) -> @Concurrent.Outcome[Array[@Sql.SqlResult], @Sql.SqlError] noraise {
  Failure(d1_unsupported_error("D1Client", "execute_batch"))
}
