/// - **Overlay**: raii-async — Effect-v4 SQL-backed KeyValueStore and ResultPersistence layers (`KeyValueStore.layerSql`, `Persistence.layerBackingSql`, `Persistence.layerSql`, `Persistence.layerBackingSqlMultiTable`, `Persistence.layerSqlMultiTable`).

///|
/// Namespace for SQL-backed `@Persistence.KeyValueStore` constructors and layers
/// (Effect `KeyValueStore.layerSql` parity).
pub(all) struct KeyValueStoreSql {}

///|
/// Namespace for SQL-backed `@Persistence.ResultPersistence` constructors and layers
/// (Effect `Persistence.{layerBackingSql, layerSql, layerBackingSqlMultiTable, layerSqlMultiTable}` parity).
pub(all) struct ResultPersistenceSql {}

///|
fn sql_map_store_error(op : String, err : SqlError) -> @Persistence.StoreError {
  @Persistence.StoreError::BackendError("\{op}: \{err.to_string()}")
}

///|
fn[A] sql_outcome_to_store(
  op : String,
  outcome : @Concurrent.Outcome[A, SqlError],
) -> @Concurrent.Outcome[A, @Persistence.StoreError] {
  match outcome {
    Success(v) => Success(v)
    Failure(e) => Failure(sql_map_store_error(op, e))
    FailureWithCleanup(e, cfs) =>
      FailureWithCleanup(sql_map_store_error(op, e), cfs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
    Defect(d) => Defect(d)
  }
}

///|
fn sql_escape_like_prefix(prefix : String) -> String {
  let sb = StringBuilder(capacity=prefix.length() + 4)
  for c in prefix {
    match c {
      '!' | '%' | '_' | '[' | ']' => {
        sb.write_char('!')
        sb.write_char(c)
      }
      _ => sb.write_char(c)
    }
  }
  sb.write_char('%')
  sb.to_string()
}

///|
fn sql_row_bytes(row : Row, col : String, idx : Int32) -> Bytes? {
  let v = match row.get(col[:]) {
    Some(x) => Some(x)
    None => row.at(idx)
  }
  match v {
    Some(Bytes(b)) => Some(b)
    Some(Text(s)) => Some(@utf8.encode(s))
    _ => None
  }
}

///|
fn sql_row_text(row : Row, col : String, idx : Int32) -> String? {
  let v = match row.get(col[:]) {
    Some(x) => Some(x)
    None => row.at(idx)
  }
  match v {
    Some(Text(s)) => Some(s)
    Some(Bytes(b)) => Some(@utf8.decode(b)) catch { _ => None }
    _ => None
  }
}

///|
fn sql_row_int64(row : Row, col : String, idx : Int32) -> Int64? {
  let v = match row.get(col[:]) {
    Some(x) => Some(x)
    None => row.at(idx)
  }
  match v {
    Some(Int(n)) => Some(n)
    Some(Double(d)) => Some(d.to_int64())
    Some(Text(s)) => Some(@string.parse_int64(s)) catch { _ => None }
    _ => None
  }
}

///|
fn sql_kv_create_table_stmt(sql : SqlClient, table_name : String) -> Statement {
  let table = identifier(table_name)
  sql.on_dialect_or_else(
    mysql=() => {
      sql.statement(
        literal("CREATE TABLE IF NOT EXISTS ") +
        table +
        literal(
          " (\n  id VARCHAR(191) PRIMARY KEY,\n  value BLOB NOT NULL,\n  value_type SMALLINT NOT NULL\n)",
        ),
      )
    },
    pg=() => {
      sql.statement(
        literal("CREATE TABLE IF NOT EXISTS ") +
        table +
        literal(
          " (\n  id TEXT PRIMARY KEY,\n  value BYTEA NOT NULL,\n  value_type SMALLINT NOT NULL\n)",
        ),
      )
    },
    mssql=() => {
      sql.statement(
        literal("IF NOT EXISTS (SELECT * FROM sysobjects WHERE name=") +
        parameter(Text(table_name)) +
        literal(" AND xtype='U') CREATE TABLE ") +
        table +
        literal(
          " (\n  id NVARCHAR(450) PRIMARY KEY,\n  value VARBINARY(MAX) NOT NULL,\n  value_type SMALLINT NOT NULL\n)",
        ),
      )
    },
    or_else=() => {
      sql.statement(
        literal("CREATE TABLE IF NOT EXISTS ") +
        table +
        literal(
          " (\n  id TEXT PRIMARY KEY,\n  value BLOB NOT NULL,\n  value_type INTEGER NOT NULL\n)",
        ),
      )
    },
  )
}

///|
fn sql_kv_upsert_stmt(
  sql : SqlClient,
  table_name : String,
  key : String,
  value : Bytes,
  value_type : Int64,
) -> Statement {
  let table = identifier(table_name)
  sql.on_dialect_or_else(
    pg=() => {
      sql.statement(
        literal("INSERT INTO ") +
        table +
        literal(" (id, value, value_type) VALUES (") +
        parameter(Text(key)) +
        literal(", ") +
        parameter(Bytes(value)) +
        literal(", ") +
        parameter(Int(value_type)) +
        literal(
          ") ON CONFLICT (id) DO UPDATE SET value=EXCLUDED.value, value_type=EXCLUDED.value_type",
        ),
      )
    },
    mysql=() => {
      sql.statement(
        literal("INSERT INTO ") +
        table +
        literal(" (id, value, value_type) VALUES (") +
        parameter(Text(key)) +
        literal(", ") +
        parameter(Bytes(value)) +
        literal(", ") +
        parameter(Int(value_type)) +
        literal(
          ") ON DUPLICATE KEY UPDATE value=VALUES(value), value_type=VALUES(value_type)",
        ),
      )
    },
    mssql=() => {
      sql.statement(
        literal("MERGE ") +
        table +
        literal(" AS target USING (SELECT ") +
        parameter(Text(key)) +
        literal(" AS id, ") +
        parameter(Bytes(value)) +
        literal(" AS value, ") +
        parameter(Int(value_type)) +
        literal(
          " AS value_type) AS source ON target.id = source.id WHEN MATCHED THEN UPDATE SET value = source.value, value_type = source.value_type WHEN NOT MATCHED THEN INSERT (id, value, value_type) VALUES (source.id, source.value, source.value_type);",
        ),
      )
    },
    or_else=() => {
      sql.statement(
        literal("INSERT INTO ") +
        table +
        literal(" (id, value, value_type) VALUES (") +
        parameter(Text(key)) +
        literal(", ") +
        parameter(Bytes(value)) +
        literal(", ") +
        parameter(Int(value_type)) +
        literal(
          ") ON CONFLICT(id) DO UPDATE SET value=excluded.value, value_type=excluded.value_type",
        ),
      )
    },
  )
}

///|
fn sql_kv_delete_prefix_stmt(
  sql : SqlClient,
  table_name : String,
  prefix : String,
) -> Statement {
  let table = identifier(table_name)
  sql.on_dialect_or_else(
    pg=() => {
      sql.statement(
        literal("DELETE FROM ") +
        table +
        literal(" WHERE id LIKE ") +
        parameter(Text(sql_escape_like_prefix(prefix))) +
        literal(" ESCAPE '!'"),
      )
    },
    mysql=() => {
      let pat = sql_escape_like_prefix(prefix)
      sql.statement(
        literal("DELETE FROM ") +
        table +
        literal(" WHERE id LIKE ") +
        parameter(Text(pat)) +
        literal(
          " ESCAPE '!' AND CONVERT(id USING utf8mb4) COLLATE utf8mb4_bin LIKE ",
        ) +
        parameter(Text(pat)) +
        literal(" ESCAPE '!'"),
      )
    },
    mssql=() => {
      let pat = sql_escape_like_prefix(prefix)
      sql.statement(
        literal("DELETE FROM ") +
        table +
        literal(" WHERE id LIKE ") +
        parameter(Text(pat)) +
        literal(" ESCAPE '!' AND id COLLATE Latin1_General_100_BIN2 LIKE ") +
        parameter(Text(pat)) +
        literal(" ESCAPE '!'"),
      )
    },
    or_else=() => {
      sql.statement(
        literal("DELETE FROM ") +
        table +
        literal(" WHERE substr(id, 1, length(") +
        parameter(Text(prefix)) +
        literal(")) = ") +
        parameter(Text(prefix)),
      )
    },
  )
}

///|
/// Create the backing table if needed and construct a SQL-backed
/// `@Persistence.KeyValueStore` over `client` (Effect `KeyValueStore.layerSql` parity).
///
/// String values are stored with `value_type = 0` (UTF-8) and binary values with
/// `value_type = 1`; reading a binary entry as a string returns Base64, matching
/// Effect 4.2.0.
pub async fn KeyValueStoreSql::make_sql(
  client : SqlClient,
  table~ : String = "effect_key_value_store",
) -> @Concurrent.Outcome[@Persistence.KeyValueStore, SqlError] noraise {
  let sql = client.without_transforms()
  match sql_kv_create_table_stmt(sql, table).execute() {
    Success(_) => ()
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
    Defect(d) => return Defect(d)
  }
  let table_id = identifier(table)
  let get_bytes = async fn(
    key : String,
  ) -> @Concurrent.Outcome[Bytes?, @Persistence.StoreError] {
    let stmt = sql.statement(
      literal("SELECT value, value_type FROM ") +
      table_id +
      literal(" WHERE id = ") +
      parameter(Text(key)),
    )
    match sql_outcome_to_store("KeyValueStoreSql::get_bytes", stmt.execute()) {
      Success(rows) =>
        if rows.is_empty() {
          Success(None)
        } else {
          let row = rows[0]
          let vtype = sql_row_int64(row, "value_type", 1).unwrap_or(-1L)
          if vtype != 0L && vtype != 1L {
            Failure(
              @Persistence.StoreError::CodecError(
                "Invalid stored value type for key \{key}: \{vtype}",
              ),
            )
          } else {
            match sql_row_bytes(row, "value", 0) {
              Some(b) => Success(Some(b))
              None =>
                Failure(
                  @Persistence.StoreError::CodecError(
                    "Missing value column for key \{key}",
                  ),
                )
            }
          }
        }
      other => other.map(_ => None)
    }
  }
  let get_string = async fn(
    key : String,
  ) -> @Concurrent.Outcome[String?, @Persistence.StoreError] {
    let stmt = sql.statement(
      literal("SELECT value, value_type FROM ") +
      table_id +
      literal(" WHERE id = ") +
      parameter(Text(key)),
    )
    match sql_outcome_to_store("KeyValueStoreSql::get", stmt.execute()) {
      Success(rows) =>
        if rows.is_empty() {
          Success(None)
        } else {
          let row = rows[0]
          let vtype = sql_row_int64(row, "value_type", 1).unwrap_or(-1L)
          match sql_row_bytes(row, "value", 0) {
            None =>
              Failure(
                @Persistence.StoreError::CodecError(
                  "Missing value column for key \{key}",
                ),
              )
            Some(bytes) =>
              if vtype == 0L {
                let decoded : String? = Some(@utf8.decode(bytes)) catch {
                  _ => None
                }
                match decoded {
                  Some(s) => Success(Some(s))
                  None =>
                    Failure(
                      @Persistence.StoreError::CodecError(
                        "Invalid UTF-8 for key \{key}",
                      ),
                    )
                }
              } else if vtype == 1L {
                Success(Some(@base64.encode(bytes)))
              } else {
                Failure(
                  @Persistence.StoreError::CodecError(
                    "Invalid stored value type for key \{key}: \{vtype}",
                  ),
                )
              }
          }
        }
      other => other.map(_ => None)
    }
  }
  let set_bytes = async fn(
    key : String,
    value : Bytes,
  ) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] {
    sql_outcome_to_store(
      "KeyValueStoreSql::set_bytes",
      sql_kv_upsert_stmt(sql, table, key, value, 1L).unprepared(),
    ).map(_ => ())
  }
  let set_string = async fn(
    key : String,
    value : String,
  ) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] {
    sql_outcome_to_store(
      "KeyValueStoreSql::set",
      sql_kv_upsert_stmt(sql, table, key, @utf8.encode(value), 0L).unprepared(),
    ).map(_ => ())
  }
  let remove = async fn(
    key : String,
  ) -> @Concurrent.Outcome[Bool, @Persistence.StoreError] {
    let stmt = sql.statement(
      literal("DELETE FROM ") +
      table_id +
      literal(" WHERE id = ") +
      parameter(Text(key)),
    )
    sql_outcome_to_store("KeyValueStoreSql::remove", stmt.raw()).map(res => {
      res.rows_affected > 0L
    })
  }
  let keys = async fn() -> @Concurrent.Outcome[
    Array[String],
    @Persistence.StoreError,
  ] {
    let stmt = sql.statement(literal("SELECT id FROM ") + table_id)
    sql_outcome_to_store("KeyValueStoreSql::keys", stmt.execute()).map(rows => {
      let out : Array[String] = Array(capacity=rows.length())
      for row in rows {
        if sql_row_text(row, "id", 0) is Some(k) {
          out.push(k)
        }
      }
      out
    })
  }
  let clear = async fn() -> @Concurrent.Outcome[Unit, @Persistence.StoreError] {
    let stmt = sql.statement(literal("DELETE FROM ") + table_id)
    sql_outcome_to_store("KeyValueStoreSql::clear", stmt.execute()).map(_ => ())
  }
  let clear_prefix = async fn(
    prefix : String,
  ) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] {
    sql_outcome_to_store(
      "KeyValueStoreSql::clear_prefix",
      sql_kv_delete_prefix_stmt(sql, table, prefix).execute(),
    ).map(_ => ())
  }
  let size = async fn() -> @Concurrent.Outcome[Int32, @Persistence.StoreError] {
    let stmt = sql.statement(
      literal("SELECT COUNT(*) as count FROM ") + table_id,
    )
    sql_outcome_to_store("KeyValueStoreSql::size", stmt.execute()).map(rows => {
      if rows.is_empty() {
        0
      } else {
        sql_row_int64(rows[0], "count", 0).unwrap_or(0L).to_int()
      }
    })
  }
  Success(
    @Persistence.KeyValueStore::custom(
      get=get_bytes,
      set=set_bytes,
      remove~,
      keys~,
      clear~,
      get_string~,
      set_string~,
      clear_prefix~,
      size~,
    ),
  )
}

///|
/// Provide a SQL-backed `@Persistence.KeyValueStore` resolved from `SqlClient::tag()`
/// in `@Layer.Context` (Effect `KeyValueStore.layerSql` parity).
pub fn KeyValueStoreSql::layer_sql(
  table~ : String = "effect_key_value_store",
  tag? : @Layer.ServiceTag[@Persistence.KeyValueStore],
) -> @Layer.Layer[SqlError] {
  let resolved = tag.unwrap_or(@Persistence.KeyValueStore::tag())
  @Layer.Layer::effect(resolved, async fn(ctx) {
    match ctx.get(SqlClient::tag()) {
      Some(client) => KeyValueStoreSql::make_sql(client, table~)
      None =>
        Failure(
          SqlError::unknown(
            "SqlClient service not found in Context",
            operation="KeyValueStoreSql::layer_sql",
          ),
        )
    }
  })
}

///|
fn sql_rp_single_create_table_stmt(
  sql : SqlClient,
  table_name : String,
) -> Statement {
  let table = identifier(table_name)
  sql.on_dialect_or_else(
    mysql=() => {
      sql.statement(
        literal("CREATE TABLE IF NOT EXISTS ") +
        table +
        literal(
          " (\n  store_id VARCHAR(191) NOT NULL,\n  id VARCHAR(191) NOT NULL,\n  value TEXT NOT NULL,\n  expires BIGINT,\n  PRIMARY KEY (store_id, id)\n)",
        ),
      )
    },
    pg=() => {
      sql.statement(
        literal("CREATE TABLE IF NOT EXISTS ") +
        table +
        literal(
          " (\n  store_id TEXT NOT NULL,\n  id TEXT NOT NULL,\n  value TEXT NOT NULL,\n  expires BIGINT,\n  PRIMARY KEY (store_id, id)\n)",
        ),
      )
    },
    mssql=() => {
      sql.statement(
        literal("IF NOT EXISTS (SELECT * FROM sysobjects WHERE name=") +
        parameter(Text(table_name)) +
        literal(" AND xtype='U') CREATE TABLE ") +
        table +
        literal(
          " (\n  store_id NVARCHAR(191) NOT NULL,\n  id NVARCHAR(191) NOT NULL,\n  value NVARCHAR(MAX) NOT NULL,\n  expires BIGINT,\n  PRIMARY KEY (store_id, id)\n)",
        ),
      )
    },
    or_else=() => {
      sql.statement(
        literal("CREATE TABLE IF NOT EXISTS ") +
        table +
        literal(
          " (\n  store_id TEXT NOT NULL,\n  id TEXT NOT NULL,\n  value TEXT NOT NULL,\n  expires INTEGER,\n  PRIMARY KEY (store_id, id)\n)",
        ),
      )
    },
  )
}

///|
fn sql_rp_multi_create_table_stmt(
  sql : SqlClient,
  table_name : String,
) -> Statement {
  let table = identifier(table_name)
  sql.on_dialect_or_else(
    mysql=() => {
      sql.statement(
        literal("CREATE TABLE IF NOT EXISTS ") +
        table +
        literal(
          " (\n  id VARCHAR(191) PRIMARY KEY,\n  value TEXT NOT NULL,\n  expires BIGINT\n)",
        ),
      )
    },
    pg=() => {
      sql.statement(
        literal("CREATE TABLE IF NOT EXISTS ") +
        table +
        literal(
          " (\n  id TEXT PRIMARY KEY,\n  value TEXT NOT NULL,\n  expires BIGINT\n)",
        ),
      )
    },
    mssql=() => {
      sql.statement(
        literal("IF NOT EXISTS (SELECT * FROM sysobjects WHERE name=") +
        parameter(Text(table_name)) +
        literal(" AND xtype='U') CREATE TABLE ") +
        table +
        literal(
          " (\n  id NVARCHAR(450) PRIMARY KEY,\n  value NVARCHAR(MAX) NOT NULL,\n  expires BIGINT\n)",
        ),
      )
    },
    or_else=() => {
      sql.statement(
        literal("CREATE TABLE IF NOT EXISTS ") +
        table +
        literal(
          " (\n  id TEXT PRIMARY KEY,\n  value TEXT NOT NULL,\n  expires INTEGER\n)",
        ),
      )
    },
  )
}

///|
fn sql_expires_value(expires : Int64?) -> SqlValue {
  match expires {
    Some(ms) => Int(ms)
    None => Null
  }
}

///|
fn sql_rp_now_ms(clock : @Concurrent.Clock?) -> Int64 {
  match clock {
    Some(c) => c.now_ms()
    None => @async.now()
  }
}

///|
async fn sql_rp_upsert_single(
  sql : SqlClient,
  table_name : String,
  store_id : String,
  entries : ArrayView[(String, String, Int64?)],
) -> @Concurrent.Outcome[Unit, SqlError] noraise {
  if entries.is_empty() {
    return Success(())
  }
  let table = identifier(table_name)
  match sql.dialect() {
    Mssql => {
      for entry in entries {
        let (key, value, expires) = entry
        let stmt = sql.statement(
          literal("MERGE ") +
          table +
          literal(" AS target USING (SELECT ") +
          parameter(Text(store_id)) +
          literal(" AS store_id, ") +
          parameter(Text(key)) +
          literal(" AS id, ") +
          parameter(Text(value)) +
          literal(" AS value, ") +
          parameter(sql_expires_value(expires)) +
          literal(
            " AS expires) AS source ON target.store_id = source.store_id AND target.id = source.id WHEN MATCHED THEN UPDATE SET value = source.value, expires = source.expires WHEN NOT MATCHED THEN INSERT (store_id, id, value, expires) VALUES (source.store_id, source.id, source.value, source.expires);",
          ),
        )
        match stmt.execute() {
          Success(_) => ()
          Failure(e) => return Failure(e)
          FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cfs) =>
            return InterruptedWithCleanup(r, cfs)
          Defect(d) => return Defect(d)
        }
      }
      Success(())
    }
    _ => {
      let records : Array[Array[(String, SqlValue)]] = Array(
        capacity=entries.length(),
      )
      for entry in entries {
        let (key, value, expires) = entry
        records.push([
          ("store_id", Text(store_id)),
          ("id", Text(key)),
          ("value", Text(value)),
          ("expires", sql_expires_value(expires)),
        ])
      }
      let stmt = sql.on_dialect_or_else(
        pg=() => {
          sql.statement(
            literal("INSERT INTO ") +
            table +
            literal(" ") +
            insert(records[:]) +
            literal(
              " ON CONFLICT (store_id, id) DO UPDATE SET value=EXCLUDED.value, expires=EXCLUDED.expires",
            ),
          )
        },
        mysql=() => {
          sql.statement(
            literal("INSERT INTO ") +
            table +
            literal(" ") +
            insert(records[:]) +
            literal(
              " ON DUPLICATE KEY UPDATE value=VALUES(value), expires=VALUES(expires)",
            ),
          )
        },
        or_else=() => {
          sql.statement(
            literal("INSERT INTO ") +
            table +
            literal(" ") +
            insert(records[:]) +
            literal(
              " ON CONFLICT(store_id, id) DO UPDATE SET value=excluded.value, expires=excluded.expires",
            ),
          )
        },
      )
      stmt.unprepared().map(_ => ())
    }
  }
}

///|
async fn sql_rp_upsert_multi(
  sql : SqlClient,
  table_name : String,
  entries : ArrayView[(String, String, Int64?)],
) -> @Concurrent.Outcome[Unit, SqlError] noraise {
  if entries.is_empty() {
    return Success(())
  }
  let table = identifier(table_name)
  match sql.dialect() {
    Mssql => {
      for entry in entries {
        let (key, value, expires) = entry
        let stmt = sql.statement(
          literal("MERGE ") +
          table +
          literal(" AS target USING (SELECT ") +
          parameter(Text(key)) +
          literal(" AS id, ") +
          parameter(Text(value)) +
          literal(" AS value, ") +
          parameter(sql_expires_value(expires)) +
          literal(
            " AS expires) AS source ON target.id = source.id WHEN MATCHED THEN UPDATE SET value = source.value, expires = source.expires WHEN NOT MATCHED THEN INSERT (id, value, expires) VALUES (source.id, source.value, source.expires);",
          ),
        )
        match stmt.execute() {
          Success(_) => ()
          Failure(e) => return Failure(e)
          FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cfs) =>
            return InterruptedWithCleanup(r, cfs)
          Defect(d) => return Defect(d)
        }
      }
      Success(())
    }
    _ => {
      let records : Array[Array[(String, SqlValue)]] = Array(
        capacity=entries.length(),
      )
      for entry in entries {
        let (key, value, expires) = entry
        records.push([
          ("id", Text(key)),
          ("value", Text(value)),
          ("expires", sql_expires_value(expires)),
        ])
      }
      let stmt = sql.on_dialect_or_else(
        pg=() => {
          sql.statement(
            literal("INSERT INTO ") +
            table +
            literal(" ") +
            insert(records[:]) +
            literal(
              " ON CONFLICT (id) DO UPDATE SET value=EXCLUDED.value, expires=EXCLUDED.expires",
            ),
          )
        },
        mysql=() => {
          sql.statement(
            literal("INSERT INTO ") +
            table +
            literal(" ") +
            insert(records[:]) +
            literal(
              " ON DUPLICATE KEY UPDATE value=VALUES(value), expires=VALUES(expires)",
            ),
          )
        },
        or_else=() => {
          sql.statement(
            literal("INSERT INTO ") +
            table +
            literal(" ") +
            insert(records[:]) +
            literal(
              " ON CONFLICT(id) DO UPDATE SET value=excluded.value, expires=excluded.expires",
            ),
          )
        },
      )
      stmt.unprepared().map(_ => ())
    }
  }
}

///|
/// Create the shared persistence table (`effect_persistence` by default) and
/// construct a SQL-backed `@Persistence.ResultPersistence` partitioning rows by
/// `store_id` (Effect `Persistence.layerBackingSql` / `layerSql` parity).
pub async fn ResultPersistenceSql::make_sql(
  client : SqlClient,
  table~ : String = "effect_persistence",
  clock~ : @Concurrent.Clock? = None,
) -> @Concurrent.Outcome[@Persistence.ResultPersistence, SqlError] noraise {
  let sql = client.without_transforms()
  match sql_rp_single_create_table_stmt(sql, table).execute() {
    Success(_) => ()
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
    Defect(d) => return Defect(d)
  }
  let table_id = identifier(table)
  // Best-effort index creation on expires (matches Effect 4.2.0 layerBackingSql).
  let idx_name = "\{table}_expires_idx"
  let create_idx = sql.on_dialect_or_else(
    mysql=() => {
      sql.statement(
        literal("CREATE INDEX \{idx_name} ON ") +
        table_id +
        literal(" (expires)"),
      )
    },
    mssql=() => {
      sql.statement(
        literal("CREATE INDEX \{idx_name} ON ") +
        table_id +
        literal(" (expires) WHERE expires IS NOT NULL"),
      )
    },
    or_else=() => {
      sql.statement(
        literal("CREATE INDEX IF NOT EXISTS \{idx_name} ON ") +
        table_id +
        literal(" (expires) WHERE expires IS NOT NULL"),
      )
    },
  )
  match create_idx.execute() {
    Success(_) | Failure(_) | FailureWithCleanup(_, _) => ()
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
    Defect(d) => return Defect(d)
  }
  let rp = @Persistence.ResultPersistence::from_backing(
    make_store=store_id => {
      @Persistence.BackingPersistenceStore::make(
        get=async fn(key, now_ms) noraise {
          let stmt = sql.statement(
            literal("SELECT value FROM ") +
            table_id +
            literal(" WHERE store_id = ") +
            parameter(Text(store_id)) +
            literal(" AND id = ") +
            parameter(Text(key)) +
            literal(" AND (expires IS NULL OR expires > ") +
            parameter(Int(now_ms)) +
            literal(")"),
          )
          match
            sql_outcome_to_store("ResultPersistenceSql::get", stmt.execute()) {
            Success(rows) =>
              if rows.is_empty() {
                Success(None)
              } else {
                match sql_row_text(rows[0], "value", 0) {
                  Some(v) => Success(Some(v))
                  None =>
                    Failure(
                      @Persistence.StoreError::CodecError(
                        "Missing value column for key \{key}",
                      ),
                    )
                }
              }
            other => other.map(_ => None)
          }
        },
        get_many=async fn(keys, now_ms) noraise {
          let stmt = sql.statement(
            literal("SELECT id, value FROM ") +
            table_id +
            literal(" WHERE store_id = ") +
            parameter(Text(store_id)) +
            literal(" AND ") +
            in_column("id", keys) +
            literal(" AND (expires IS NULL OR expires > ") +
            parameter(Int(now_ms)) +
            literal(")"),
          )
          match
            sql_outcome_to_store(
              "ResultPersistenceSql::get_many",
              stmt.unprepared(),
            ) {
            Success(rows) => {
              let found : Map[String, String] = Map([], capacity=rows.length())
              for row in rows {
                if sql_row_text(row, "id", 0) is Some(k) &&
                  sql_row_text(row, "value", 1) is Some(v) {
                  found[k] = v
                }
              }
              let out : Array[String?] = Array(capacity=keys.length())
              for k in keys {
                out.push(found.get(k))
              }
              Success(out)
            }
            other => other.map(_ => [])
          }
        },
        set=async fn(key, value, expires) noraise {
          sql_outcome_to_store(
            "ResultPersistenceSql::set",
            sql_rp_upsert_single(
              sql,
              table,
              store_id,
              [(key, value, expires)][:],
            ),
          )
        },
        set_many=async fn(entries) noraise {
          sql_outcome_to_store(
            "ResultPersistenceSql::set_many",
            sql_rp_upsert_single(sql, table, store_id, entries),
          )
        },
        remove=async fn(key) noraise {
          let stmt = sql.statement(
            literal("DELETE FROM ") +
            table_id +
            literal(" WHERE store_id = ") +
            parameter(Text(store_id)) +
            literal(" AND id = ") +
            parameter(Text(key)),
          )
          sql_outcome_to_store("ResultPersistenceSql::remove", stmt.raw()).map(res => {
            res.rows_affected > 0L
          })
        },
        clear=async fn() noraise {
          let stmt = sql.statement(
            literal("DELETE FROM ") +
            table_id +
            literal(" WHERE store_id = ") +
            parameter(Text(store_id)),
          )
          sql_outcome_to_store("ResultPersistenceSql::clear", stmt.execute()).map(_ => {
              ()
            },
          )
        },
      )
    },
    clock~,
  )
  Success(rp)
}

///|
/// Construct a SQL-backed `@Persistence.ResultPersistence` using a dedicated
/// table `<table_prefix>_<store_id>` per store (Effect
/// `Persistence.layerBackingSqlMultiTable` / `layerSqlMultiTable` parity).
///
/// Each store's table is created lazily on its first async operation, followed
/// by a best-effort cleanup of expired rows.
pub fn ResultPersistenceSql::make_sql_multi_table(
  client : SqlClient,
  table_prefix~ : String = "effect_persistence",
  clock~ : @Concurrent.Clock? = None,
) -> @Persistence.ResultPersistence {
  let sql = client.without_transforms()
  @Persistence.ResultPersistence::from_backing(
    make_store=store_id => {
      let table_name = "\{table_prefix}_\{store_id}"
      let table_id = identifier(table_name)
      let initialized : Ref[Bool] = Ref(false)
      let ensure_table = async fn(
        op : String,
      ) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
        if initialized.val {
          return Success(())
        }
        match
          sql_outcome_to_store(
            op,
            sql_rp_multi_create_table_stmt(sql, table_name).execute(),
          ) {
          Success(_) => ()
          other => return other.map(_ => ())
        }
        let cleanup = sql.statement(
          literal("DELETE FROM ") +
          table_id +
          literal(" WHERE expires IS NOT NULL AND expires <= ") +
          parameter(Int(sql_rp_now_ms(clock))),
        )
        match cleanup.execute() {
          Success(_) | Failure(_) | FailureWithCleanup(_, _) => ()
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cfs) =>
            return InterruptedWithCleanup(r, cfs)
          Defect(d) => return Defect(d)
        }
        initialized.val = true
        Success(())
      }
      @Persistence.BackingPersistenceStore::make(
        get=async fn(key, now_ms) noraise {
          match ensure_table("ResultPersistenceSql::multi_table::get") {
            Success(_) => ()
            other => return other.map(_ => None)
          }
          let stmt = sql.statement(
            literal("SELECT value FROM ") +
            table_id +
            literal(" WHERE id = ") +
            parameter(Text(key)) +
            literal(" AND (expires IS NULL OR expires > ") +
            parameter(Int(now_ms)) +
            literal(")"),
          )
          match
            sql_outcome_to_store(
              "ResultPersistenceSql::multi_table::get",
              stmt.execute(),
            ) {
            Success(rows) =>
              if rows.is_empty() {
                Success(None)
              } else {
                match sql_row_text(rows[0], "value", 0) {
                  Some(v) => Success(Some(v))
                  None =>
                    Failure(
                      @Persistence.StoreError::CodecError(
                        "Missing value column for key \{key}",
                      ),
                    )
                }
              }
            other => other.map(_ => None)
          }
        },
        get_many=async fn(keys, now_ms) noraise {
          match ensure_table("ResultPersistenceSql::multi_table::get_many") {
            Success(_) => ()
            other => return other.map(_ => [])
          }
          let stmt = sql.statement(
            literal("SELECT id, value FROM ") +
            table_id +
            literal(" WHERE ") +
            in_column("id", keys) +
            literal(" AND (expires IS NULL OR expires > ") +
            parameter(Int(now_ms)) +
            literal(")"),
          )
          match
            sql_outcome_to_store(
              "ResultPersistenceSql::multi_table::get_many",
              stmt.unprepared(),
            ) {
            Success(rows) => {
              let found : Map[String, String] = Map([], capacity=rows.length())
              for row in rows {
                if sql_row_text(row, "id", 0) is Some(k) &&
                  sql_row_text(row, "value", 1) is Some(v) {
                  found[k] = v
                }
              }
              let out : Array[String?] = Array(capacity=keys.length())
              for k in keys {
                out.push(found.get(k))
              }
              Success(out)
            }
            other => other.map(_ => [])
          }
        },
        set=async fn(key, value, expires) noraise {
          match ensure_table("ResultPersistenceSql::multi_table::set") {
            Success(_) => ()
            other => return other
          }
          sql_outcome_to_store(
            "ResultPersistenceSql::multi_table::set",
            sql_rp_upsert_multi(sql, table_name, [(key, value, expires)][:]),
          )
        },
        set_many=async fn(entries) noraise {
          if entries.is_empty() {
            return Success(())
          }
          match ensure_table("ResultPersistenceSql::multi_table::set_many") {
            Success(_) => ()
            other => return other
          }
          sql_outcome_to_store(
            "ResultPersistenceSql::multi_table::set_many",
            sql_rp_upsert_multi(sql, table_name, entries),
          )
        },
        remove=async fn(key) noraise {
          match ensure_table("ResultPersistenceSql::multi_table::remove") {
            Success(_) => ()
            other => return other.map(_ => false)
          }
          let stmt = sql.statement(
            literal("DELETE FROM ") +
            table_id +
            literal(" WHERE id = ") +
            parameter(Text(key)),
          )
          sql_outcome_to_store(
            "ResultPersistenceSql::multi_table::remove",
            stmt.raw(),
          ).map(res => res.rows_affected > 0L)
        },
        clear=async fn() noraise {
          match ensure_table("ResultPersistenceSql::multi_table::clear") {
            Success(_) => ()
            other => return other
          }
          let stmt = sql.statement(literal("DELETE FROM ") + table_id)
          sql_outcome_to_store(
            "ResultPersistenceSql::multi_table::clear",
            stmt.execute(),
          ).map(_ => ())
        },
      )
    },
    clock~,
  )
}

///|
/// Provide a SQL single-table backing `@Persistence.ResultPersistence` resolved
/// from `SqlClient::tag()` in `@Layer.Context` (Effect `Persistence.layerBackingSql` parity).
pub fn ResultPersistenceSql::layer_backing_sql(
  table~ : String = "effect_persistence",
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[@Persistence.ResultPersistence],
) -> @Layer.Layer[SqlError] {
  let resolved = tag.unwrap_or(@Persistence.ResultPersistence::tag())
  @Layer.Layer::effect(resolved, async fn(ctx) {
    match ctx.get(SqlClient::tag()) {
      Some(client) => ResultPersistenceSql::make_sql(client, table~, clock~)
      None =>
        Failure(
          SqlError::unknown(
            "SqlClient service not found in Context",
            operation="ResultPersistenceSql::layer_backing_sql",
          ),
        )
    }
  })
}

///|
/// Provide a SQL single-table `@Persistence.ResultPersistence` resolved from
/// `SqlClient::tag()` in `@Layer.Context` (Effect `Persistence.layerSql` parity).
pub fn ResultPersistenceSql::layer_sql(
  table~ : String = "effect_persistence",
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[@Persistence.ResultPersistence],
) -> @Layer.Layer[SqlError] {
  ResultPersistenceSql::layer_backing_sql(table~, clock~, tag?)
}

///|
/// Provide a SQL multi-table backing `@Persistence.ResultPersistence` resolved
/// from `SqlClient::tag()` in `@Layer.Context` (Effect
/// `Persistence.layerBackingSqlMultiTable` parity).
pub fn ResultPersistenceSql::layer_backing_sql_multi_table(
  table_prefix~ : String = "effect_persistence",
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[@Persistence.ResultPersistence],
) -> @Layer.Layer[SqlError] {
  let resolved = tag.unwrap_or(@Persistence.ResultPersistence::tag())
  @Layer.Layer::sync_outcome(resolved, ctx => {
    match ctx.get(SqlClient::tag()) {
      Some(client) =>
        Success(
          ResultPersistenceSql::make_sql_multi_table(
            client,
            table_prefix~,
            clock~,
          ),
        )
      None =>
        Failure(
          SqlError::unknown(
            "SqlClient service not found in Context",
            operation="ResultPersistenceSql::layer_backing_sql_multi_table",
          ),
        )
    }
  })
}

///|
/// Provide a SQL multi-table `@Persistence.ResultPersistence` resolved from
/// `SqlClient::tag()` in `@Layer.Context` (Effect `Persistence.layerSqlMultiTable` parity).
pub fn ResultPersistenceSql::layer_sql_multi_table(
  table_prefix~ : String = "effect_persistence",
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[@Persistence.ResultPersistence],
) -> @Layer.Layer[SqlError] {
  ResultPersistenceSql::layer_backing_sql_multi_table(
    table_prefix~,
    clock~,
    tag?,
  )
}
