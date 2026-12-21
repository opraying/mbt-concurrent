///|
/// Configuration for `D1Client` (Cloudflare D1 over `@Sql.SqlClient`).
pub struct D1Config {
  database_name : String
  transform_query_names : ((String) -> String)?
  transform_result_names : ((String) -> String)?
  span_attributes : Array[(String, String)]
}

///|
/// Creates a `D1Config` with optional identifier/column transforms and span tags.
pub fn D1Config::make(
  database_name~ : String = "DB",
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  span_attributes~ : ArrayView[(String, String)] = [],
) -> D1Config {
  {
    database_name,
    transform_query_names,
    transform_result_names,
    span_attributes: span_attributes.to_owned(),
  }
}

///|
/// Configuration for `DoSqliteClient` (Cloudflare Durable Object `ctx.storage.sql`).
pub struct DoSqliteConfig {
  database_name : String
  transform_query_names : ((String) -> String)?
  transform_result_names : ((String) -> String)?
  span_attributes : Array[(String, String)]
}

///|
/// Creates a `DoSqliteConfig` with optional identifier/column transforms and span tags.
pub fn DoSqliteConfig::make(
  database_name~ : String = "DO_SQLITE",
  transform_query_names? : (String) -> String,
  transform_result_names? : (String) -> String,
  span_attributes~ : ArrayView[(String, String)] = [],
) -> DoSqliteConfig {
  {
    database_name,
    transform_query_names,
    transform_result_names,
    span_attributes: span_attributes.to_owned(),
  }
}

///|
fn d1_unsupported_error(driver : String, op : String) -> @Sql.SqlError {
  @Sql.SqlError::connection(
    driver + " requires target=js (Cloudflare Workers runtime)",
    operation=op,
  )
}

///|
fn make_sqlite_compiler(
  transform_query_names : ((String) -> String)?,
) -> @Sql.Compiler {
  match transform_query_names {
    Some(tf) => @Sql.Compiler::sqlite(transform=tf)
    None => @Sql.Compiler::sqlite()
  }
}

///|
fn make_sqlite_row_transform(
  transform_result_names : ((String) -> String)?,
) -> ((ArrayView[@Sql.Row]) -> Array[@Sql.Row])? {
  match transform_result_names {
    Some(tf) => {
      let dt = @Sql.default_transforms(tf)
      Some(rows => dt.array(rows))
    }
    None => None
  }
}

///|
fn make_sqlite_span_attrs(
  database_name : String,
  span_attributes : ArrayView[(String, String)],
) -> Array[(String, String)] {
  let attrs : Array[(String, String)] = [
    ("db.system.name", "sqlite"),
    ("db.namespace", database_name),
  ]
  for pair in span_attributes {
    attrs.push(pair)
  }
  attrs
}

///|
#warnings("-unused_async")
fn build_sqlite_client(
  conn : @Sql.SqlConnection,
  driver : String,
  database_name : String,
  transform_query_names : ((String) -> String)?,
  transform_result_names : ((String) -> String)?,
  span_attributes : ArrayView[(String, String)],
  tx_disabled_msg : String,
) -> @Sql.SqlClient {
  let acq = @Sql.SqlClient::make_sqlite_acquirers(connection=conn, is_transaction=_ => {
    false
  })
  let attrs = make_sqlite_span_attrs(database_name, span_attributes)
  let compiler = make_sqlite_compiler(transform_query_names)
  let transform_rows = make_sqlite_row_transform(transform_result_names)
  @Sql.SqlClient::make(
    acquirer=acq.acquirer,
    transaction_acquirer=acq.transaction_acquirer,
    compiler~,
    driver~,
    transform_rows?,
    span_attributes=attrs,
    begin="",
    on_commit_failure=acq.on_commit_failure,
    is_transaction=_ => false,
    tx_disabled_msg~,
  )
}
