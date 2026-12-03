/// - **Overlay**: raii-async — Effect-v4 `PersistedQueue` SQL migrations and SQL-backed queue storage layers (`migrationsSql`, `layerMigrationsSql`, `makeStorageSql`, `layerStorageSql`, `makeStoreSql`, `layerStoreSql`).

///|
/// Namespace for SQL-backed `PersistedQueue` migrations and store constructors
/// (Effect `PersistedQueue.{migrationsSql, layerMigrationsSql, makeStorageSql, layerStorageSql, makeStoreSql, layerStoreSql}` parity).
pub(all) struct PersistedQueueSql {}

///|
async fn pq_run_stmt(
  stmt : Statement,
) -> @Concurrent.Outcome[Unit, SqlError] noraise {
  match stmt.execute() {
    Success(_) => Success(())
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
    Defect(d) => Defect(d)
  }
}

///|
async fn pq_run_stmt_ignore_err(
  stmt : Statement,
) -> @Concurrent.Outcome[Unit, SqlError] noraise {
  match stmt.execute() {
    Success(_) | Failure(_) | FailureWithCleanup(_, _) => Success(())
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
    Defect(d) => Defect(d)
  }
}

///|
fn pq_sql_migrations(
  client : SqlClient,
  table_name : String,
) -> MigrationLoader {
  let raw_client = client.without_transforms()
  let m1 : MigrationRun = async fn(
    tx,
  ) -> @Concurrent.Outcome[Unit, SqlError] noraise {
    let sql = tx.without_transforms()
    let table_id = identifier(table_name)
    let create_table = sql.on_dialect_or_else(
      pg=() => {
        sql.statement(
          literal("CREATE TABLE IF NOT EXISTS ") +
          table_id +
          literal(
            " (\n  sequence SERIAL PRIMARY KEY,\n  id VARCHAR(36) NOT NULL,\n  queue_name VARCHAR(100) NOT NULL,\n  element TEXT NOT NULL,\n  completed BOOLEAN NOT NULL,\n  attempts INTEGER NOT NULL DEFAULT 0,\n  last_failure TEXT NULL,\n  acquired_at TIMESTAMP NULL,\n  acquired_by UUID NULL,\n  created_at TIMESTAMP NOT NULL,\n  updated_at TIMESTAMP NOT NULL\n)",
          ),
        )
      },
      mysql=() => {
        sql.statement(
          literal("CREATE TABLE IF NOT EXISTS ") +
          table_id +
          literal(
            " (\n  sequence BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,\n  id VARCHAR(36) NOT NULL,\n  queue_name VARCHAR(100) NOT NULL,\n  element TEXT NOT NULL,\n  completed BOOLEAN NOT NULL,\n  attempts INT NOT NULL DEFAULT 0,\n  last_failure TEXT NULL,\n  acquired_at DATETIME NULL,\n  acquired_by VARCHAR(36) NULL,\n  created_at DATETIME NOT NULL,\n  updated_at DATETIME NOT NULL\n)",
          ),
        )
      },
      mssql=() => {
        sql.statement(
          literal("IF NOT EXISTS (SELECT * FROM sysobjects WHERE name=") +
          param(table_name) +
          literal(" AND xtype='U') CREATE TABLE ") +
          table_id +
          literal(
            " (\n  sequence INT IDENTITY(1,1) PRIMARY KEY,\n  id NVARCHAR(36) NOT NULL,\n  queue_name NVARCHAR(100) NOT NULL,\n  element NVARCHAR(MAX) NOT NULL,\n  completed BIT NOT NULL,\n  attempts INT NOT NULL DEFAULT 0,\n  last_failure NVARCHAR(MAX) NULL,\n  acquired_at DATETIME2 NULL,\n  acquired_by UNIQUEIDENTIFIER NULL,\n  created_at DATETIME2 NOT NULL,\n  updated_at DATETIME2 NOT NULL\n)",
          ),
        )
      },
      or_else=() => {
        sql.statement(
          literal("CREATE TABLE IF NOT EXISTS ") +
          table_id +
          literal(
            " (\n  sequence INTEGER PRIMARY KEY AUTOINCREMENT,\n  id TEXT NOT NULL,\n  queue_name TEXT NOT NULL,\n  element TEXT NOT NULL,\n  completed BOOLEAN NOT NULL,\n  attempts INTEGER NOT NULL DEFAULT 0,\n  last_failure TEXT NULL,\n  acquired_at DATETIME NULL,\n  acquired_by TEXT NULL,\n  created_at DATETIME NOT NULL,\n  updated_at DATETIME NOT NULL\n)",
          ),
        )
      },
    )
    match pq_run_stmt(create_table) {
      Success(_) => ()
      other => return other
    }
    let idx_id = identifier("idx_\{table_name}_id")
    let idx_take = identifier("idx_\{table_name}_take")
    let idx_update = identifier("idx_\{table_name}_update")
    let run_idx = async fn(
      frag : Fragment,
      ignore_mysql : Bool,
    ) -> @Concurrent.Outcome[Unit, SqlError] noraise {
      if ignore_mysql {
        pq_run_stmt_ignore_err(sql.statement(frag))
      } else {
        pq_run_stmt(sql.statement(frag))
      }
    }
    let (id_frag, id_ign) = sql.on_dialect_or_else(
      mssql=() => {
        (
          literal(
            "IF NOT EXISTS (SELECT * FROM sys.indexes WHERE name = N'idx_\{table_name}_id') CREATE UNIQUE INDEX ",
          ) +
          idx_id +
          literal(" ON ") +
          table_id +
          literal(" (id, queue_name)"),
          false,
        )
      },
      mysql=() => {
        (
          literal("CREATE UNIQUE INDEX ") +
          idx_id +
          literal(" ON ") +
          table_id +
          literal(" (id, queue_name)"),
          true,
        )
      },
      or_else=() => {
        (
          literal("CREATE UNIQUE INDEX IF NOT EXISTS ") +
          idx_id +
          literal(" ON ") +
          table_id +
          literal(" (id, queue_name)"),
          false,
        )
      },
    )
    match run_idx(id_frag, id_ign) {
      Success(_) => ()
      other => return other
    }
    let (take_frag, take_ign) = sql.on_dialect_or_else(
      mssql=() => {
        (
          literal(
            "IF NOT EXISTS (SELECT * FROM sys.indexes WHERE name = N'idx_\{table_name}_take') CREATE INDEX ",
          ) +
          idx_take +
          literal(" ON ") +
          table_id +
          literal(" (queue_name, completed, attempts, acquired_at)"),
          false,
        )
      },
      mysql=() => {
        (
          literal("CREATE INDEX ") +
          idx_take +
          literal(" ON ") +
          table_id +
          literal(" (queue_name, completed, attempts, acquired_at)"),
          true,
        )
      },
      or_else=() => {
        (
          literal("CREATE INDEX IF NOT EXISTS ") +
          idx_take +
          literal(" ON ") +
          table_id +
          literal(" (queue_name, completed, attempts, acquired_at)"),
          false,
        )
      },
    )
    match run_idx(take_frag, take_ign) {
      Success(_) => ()
      other => return other
    }
    let (upd_frag, upd_ign) = sql.on_dialect_or_else(
      mssql=() => {
        (
          literal(
            "IF NOT EXISTS (SELECT * FROM sys.indexes WHERE name = N'idx_\{table_name}_update') CREATE INDEX ",
          ) +
          idx_update +
          literal(" ON ") +
          table_id +
          literal(" (sequence, acquired_by)"),
          false,
        )
      },
      mysql=() => {
        (
          literal("CREATE INDEX ") +
          idx_update +
          literal(" ON ") +
          table_id +
          literal(" (sequence, acquired_by)"),
          true,
        )
      },
      or_else=() => {
        (
          literal("CREATE INDEX IF NOT EXISTS ") +
          idx_update +
          literal(" ON ") +
          table_id +
          literal(" (sequence, acquired_by)"),
          false,
        )
      },
    )
    run_idx(upd_frag, upd_ign)
  }
  let m2 : MigrationRun = async fn(
    tx,
  ) -> @Concurrent.Outcome[Unit, SqlError] noraise {
    let sql = tx.without_transforms()
    let table_id = identifier(table_name)
    let take_idx = identifier("idx_\{table_name}_take")
    let stmts : Array[Fragment] = sql.on_dialect_or_else(
      pg=() => {
        [
          literal("DROP INDEX IF EXISTS ") + take_idx,
          literal("ALTER TABLE ") +
          table_id +
          literal(
            " ADD COLUMN state VARCHAR(10), ADD COLUMN visible_at TIMESTAMP",
          ),
          literal("UPDATE ") +
          table_id +
          literal(
            " SET state = CASE WHEN completed THEN 'completed' ELSE 'pending' END, visible_at = updated_at",
          ),
          literal("ALTER TABLE ") +
          table_id +
          literal(
            " ALTER COLUMN sequence TYPE BIGINT, ALTER COLUMN id TYPE VARCHAR(255), ALTER COLUMN queue_name TYPE VARCHAR(255), ALTER COLUMN state SET NOT NULL, ALTER COLUMN visible_at SET NOT NULL, DROP COLUMN completed",
          ),
          literal("CREATE INDEX ") +
          take_idx +
          literal(" ON ") +
          table_id +
          literal(" (queue_name, visible_at) WHERE state = 'pending'"),
        ]
      },
      mysql=() => {
        [
          literal("DROP INDEX ") + take_idx + literal(" ON ") + table_id,
          literal("ALTER TABLE ") +
          table_id +
          literal(
            " MODIFY COLUMN id VARCHAR(255) NOT NULL, MODIFY COLUMN queue_name VARCHAR(255) NOT NULL, MODIFY COLUMN element MEDIUMTEXT NOT NULL, MODIFY COLUMN last_failure MEDIUMTEXT NULL, ADD COLUMN state VARCHAR(10) NULL, ADD COLUMN visible_at DATETIME NULL",
          ),
          literal("UPDATE ") +
          table_id +
          literal(
            " SET state = CASE WHEN completed THEN 'completed' ELSE 'pending' END, visible_at = updated_at",
          ),
          literal("ALTER TABLE ") +
          table_id +
          literal(
            " MODIFY COLUMN state VARCHAR(10) NOT NULL, MODIFY COLUMN visible_at DATETIME NOT NULL, DROP COLUMN completed",
          ),
          literal("CREATE INDEX ") +
          take_idx +
          literal(" ON ") +
          table_id +
          literal(" (queue_name, state, visible_at)"),
        ]
      },
      mssql=() => {
        let up_name = "\{table_name}_upgrade"
        let up_id = identifier(up_name)
        [
          literal("CREATE TABLE ") +
          up_id +
          literal(
            " (\n  sequence BIGINT IDENTITY(1,1) PRIMARY KEY,\n  id NVARCHAR(255) NOT NULL,\n  queue_name NVARCHAR(255) NOT NULL,\n  element NVARCHAR(MAX) NOT NULL,\n  state NVARCHAR(10) NOT NULL,\n  attempts INT NOT NULL DEFAULT 0,\n  last_failure NVARCHAR(MAX) NULL,\n  visible_at DATETIME2 NOT NULL,\n  acquired_at DATETIME2 NULL,\n  acquired_by UNIQUEIDENTIFIER NULL,\n  created_at DATETIME2 NOT NULL,\n  updated_at DATETIME2 NOT NULL\n)",
          ),
          literal("SET IDENTITY_INSERT ") +
          up_id +
          literal(" ON; INSERT INTO ") +
          up_id +
          literal(
            " (sequence, id, queue_name, element, state, attempts, last_failure, visible_at, acquired_at, acquired_by, created_at, updated_at) SELECT sequence, id, queue_name, element, CASE WHEN completed = 1 THEN 'completed' ELSE 'pending' END, attempts, last_failure, updated_at, acquired_at, acquired_by, created_at, updated_at FROM ",
          ) +
          table_id +
          literal("; SET IDENTITY_INSERT ") +
          up_id +
          literal(" OFF"),
          literal("DROP TABLE ") + table_id,
          literal("EXEC sp_rename ") +
          param(up_name) +
          literal(", ") +
          param(table_name),
          literal("CREATE UNIQUE INDEX ") +
          identifier("idx_\{table_name}_id") +
          literal(" ON ") +
          table_id +
          literal(" (id, queue_name)"),
          literal("CREATE INDEX ") +
          identifier("idx_\{table_name}_update") +
          literal(" ON ") +
          table_id +
          literal(" (sequence, acquired_by)"),
          literal("CREATE INDEX ") +
          take_idx +
          literal(" ON ") +
          table_id +
          literal(" (queue_name, visible_at) WHERE state = 'pending'"),
        ]
      },
      or_else=() => {
        let up_id = identifier("\{table_name}_upgrade")
        [
          literal("DROP INDEX IF EXISTS ") + take_idx,
          literal("CREATE TABLE ") +
          up_id +
          literal(
            " (\n  sequence INTEGER PRIMARY KEY AUTOINCREMENT,\n  id TEXT NOT NULL,\n  queue_name TEXT NOT NULL,\n  element TEXT NOT NULL,\n  state TEXT NOT NULL,\n  attempts INTEGER NOT NULL DEFAULT 0,\n  last_failure TEXT NULL,\n  visible_at DATETIME NOT NULL,\n  acquired_at DATETIME NULL,\n  acquired_by TEXT NULL,\n  created_at DATETIME NOT NULL,\n  updated_at DATETIME NOT NULL\n)",
          ),
          literal("INSERT INTO ") +
          up_id +
          literal(
            " (sequence, id, queue_name, element, state, attempts, last_failure, visible_at, acquired_at, acquired_by, created_at, updated_at) SELECT sequence, id, queue_name, element, CASE WHEN completed THEN 'completed' ELSE 'pending' END, attempts, last_failure, updated_at, acquired_at, acquired_by, created_at, updated_at FROM ",
          ) +
          table_id,
          literal("DROP TABLE ") + table_id,
          literal("ALTER TABLE ") + up_id + literal(" RENAME TO ") + table_id,
          literal("CREATE UNIQUE INDEX ") +
          identifier("idx_\{table_name}_id") +
          literal(" ON ") +
          table_id +
          literal(" (id, queue_name)"),
          literal("CREATE INDEX ") +
          identifier("idx_\{table_name}_update") +
          literal(" ON ") +
          table_id +
          literal(" (sequence, acquired_by)"),
          literal("CREATE INDEX ") +
          take_idx +
          literal(" ON ") +
          table_id +
          literal(" (queue_name, visible_at) WHERE state = 'pending'"),
        ]
      },
    )
    for frag in stmts {
      match pq_run_stmt(sql.statement(frag)) {
        Success(_) => ()
        other => return other
      }
    }
    Success(())
  }
  let entries : Array[(String, MigrationRun)] = [
    ("0001_create_table", m1),
    ("0002_upgrade_schema", m2),
  ]
  // Keep 0003 PostgreSQL-only: recording it on other dialects would require
  // history-table INSERT privileges for previously migrated queues to start.
  if raw_client.dialect() == Pg {
    let m3 : MigrationRun = async fn(
      tx,
    ) -> @Concurrent.Outcome[Unit, SqlError] noraise {
      let sql = tx.without_transforms()
      let (relation, _) = sql
        .statement(identifier(table_name))
        .compile(without_transform=true)
      let res = sql
        .sql(["SELECT pg_get_serial_sequence(", ", 'sequence') AS sequence"], [
          relation,
        ])
        .execute()
      match res {
        Success(rows) =>
          if rows.length() > 0 {
            match rows[0].get("sequence") {
              Some(Text(seq_name)) if seq_name != "" =>
                pq_run_stmt(
                  sql.statement(
                    literal("ALTER SEQUENCE ") +
                    literal(seq_name) +
                    literal(" AS bigint"),
                  ),
                )
              _ => Success(())
            }
          } else {
            Success(())
          }
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    }
    entries.push(("0003_widen_sequence", m3))
  }
  from_record(entries[:])
}

///|
/// Return a `MigrationLoader` for the SQL `PersistedQueue` table, defaulting to
/// `"effect_queue"` (Effect `PersistedQueue.migrationsSql` parity).
///
/// Pass the loader to `Migrator::run` with `table="\{table_name}_migrations"` to
/// share migration history with `layer_migrations_sql` and `make_store_sql`.
pub fn PersistedQueueSql::migrations_sql(
  client : SqlClient,
  table_name~ : String = "effect_queue",
) -> MigrationLoader {
  pq_sql_migrations(client, table_name)
}

///|
/// Run the SQL `PersistedQueue` migrations without providing a store
/// (Effect `PersistedQueue.layerMigrationsSql` parity).
///
/// Resolves `SqlClient::tag()` from the input `@Layer.Context` and records
/// migration history in `\{table_name}_migrations`.
pub fn PersistedQueueSql::layer_migrations_sql(
  table_name~ : String = "effect_queue",
) -> @Layer.Layer[MigrationError] {
  @Layer.Layer::effect_discard(async fn(ctx, _scope) {
    let client = match ctx.get(SqlClient::tag()) {
      Some(c) => c
      None =>
        return Failure(
          MigrationError(
            kind=BadState,
            message="SqlClient service not found in Context",
            cause=None,
          ),
        )
    }
    match
      Migrator::make().run(
        client,
        loader=PersistedQueueSql::migrations_sql(client, table_name~),
        table="\{table_name}_migrations",
      ) {
      Success(_) => Success(())
      Failure(e) => Failure(e)
      FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
      Defect(d) => Defect(d)
    }
  })
}

///|
fn sql_kv_error(err : SqlError) -> @Persistence.StoreError {
  @Persistence.StoreError::BackendError("\{err}")
}

///|
fn sql_backed_kv_store(
  client : SqlClient,
  table_name : String,
) -> @Persistence.KeyValueStore {
  let sql = client.without_transforms()
  let tbl = identifier(table_name)
  let queue_tag = "__kv__"
  @Persistence.KeyValueStore::custom(
    get=async fn(key) {
      let stmt = sql.statement(
        literal("SELECT element FROM ") +
        tbl +
        literal(" WHERE queue_name = ") +
        param(queue_tag) +
        literal(" AND id = ") +
        param(key),
      )
      match stmt.execute() {
        Success(rows) =>
          if rows.length() == 0 {
            Success(None)
          } else {
            match rows[0].get("element") {
              Some(Text(encoded)) => {
                let decoded : Bytes? = Some(@base64.decode(encoded[:])) catch {
                  _ => None
                }
                match decoded {
                  Some(raw) => Success(Some(raw))
                  None =>
                    Failure(
                      @Persistence.StoreError::CodecError(
                        "invalid base64 payload for key \{key}",
                      ),
                    )
                }
              }
              Some(Bytes(raw)) => Success(Some(raw))
              _ => Success(None)
            }
          }
        Failure(e) => Failure(sql_kv_error(e))
        FailureWithCleanup(e, cs) => FailureWithCleanup(sql_kv_error(e), cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
    set=async fn(key, value) {
      let encoded = @base64.encode(value[:])
      let del_stmt = sql.statement(
        literal("DELETE FROM ") +
        tbl +
        literal(" WHERE queue_name = ") +
        param(queue_tag) +
        literal(" AND id = ") +
        param(key),
      )
      match del_stmt.execute() {
        Success(_) => ()
        Failure(e) => return Failure(sql_kv_error(e))
        FailureWithCleanup(e, cs) =>
          return FailureWithCleanup(sql_kv_error(e), cs)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
        Defect(d) => return Defect(d)
      }
      let ins_stmt = sql.statement(
        literal("INSERT INTO ") +
        tbl +
        literal(
          " (id, queue_name, element, state, attempts, visible_at, created_at, updated_at) VALUES (",
        ) +
        param(key) +
        literal(", ") +
        param(queue_tag) +
        literal(", ") +
        param(encoded) +
        literal(
          ", 'pending', 0, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)",
        ),
      )
      match ins_stmt.execute() {
        Success(_) => Success(())
        Failure(e) => Failure(sql_kv_error(e))
        FailureWithCleanup(e, cs) => FailureWithCleanup(sql_kv_error(e), cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
    remove=async fn(key) {
      let del_stmt = sql.statement(
        literal("DELETE FROM ") +
        tbl +
        literal(" WHERE queue_name = ") +
        param(queue_tag) +
        literal(" AND id = ") +
        param(key),
      )
      match del_stmt.raw() {
        Success(res) => Success(res.rows_affected > 0L)
        Failure(e) => Failure(sql_kv_error(e))
        FailureWithCleanup(e, cs) => FailureWithCleanup(sql_kv_error(e), cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
    keys=async fn() {
      let stmt = sql.statement(
        literal("SELECT id FROM ") +
        tbl +
        literal(" WHERE queue_name = ") +
        param(queue_tag) +
        literal(" ORDER BY sequence ASC"),
      )
      match stmt.execute() {
        Success(rows) => {
          let out : Array[String] = []
          for row in rows {
            if row.get("id") is Some(Text(k)) {
              out.push(k)
            }
          }
          Success(out)
        }
        Failure(e) => Failure(sql_kv_error(e))
        FailureWithCleanup(e, cs) => FailureWithCleanup(sql_kv_error(e), cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
    clear=async fn() {
      let stmt = sql.statement(
        literal("DELETE FROM ") +
        tbl +
        literal(" WHERE queue_name = ") +
        param(queue_tag),
      )
      match stmt.execute() {
        Success(_) => Success(())
        Failure(e) => Failure(sql_kv_error(e))
        FailureWithCleanup(e, cs) => FailureWithCleanup(sql_kv_error(e), cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  )
}

///|
/// Create a SQL-backed `@Persistence.PersistedQueueFactory` without running
/// migrations or checking the schema (Effect `PersistedQueue.makeStorageSql` parity).
///
/// Apply migrations first with `layer_migrations_sql` or pass `migrations_sql`
/// to `Migrator::run`.
pub fn PersistedQueueSql::make_storage_sql(
  client : SqlClient,
  table_name~ : String = "effect_queue",
) -> @Persistence.PersistedQueueFactory {
  @Persistence.PersistedQueue::make_factory(
    sql_backed_kv_store(client, table_name),
  )
}

///|
/// Run SQL queue migrations and then create a SQL-backed
/// `@Persistence.PersistedQueueFactory` (Effect `PersistedQueue.makeStoreSql` parity).
pub async fn PersistedQueueSql::make_store_sql(
  client : SqlClient,
  table_name~ : String = "effect_queue",
) -> @Concurrent.Outcome[@Persistence.PersistedQueueFactory, MigrationError] noraise {
  match
    Migrator::make().run(
      client,
      loader=PersistedQueueSql::migrations_sql(client, table_name~),
      table="\{table_name}_migrations",
    ) {
    Success(_) =>
      Success(PersistedQueueSql::make_storage_sql(client, table_name~))
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
    Defect(d) => Defect(d)
  }
}

///|
/// Provide a SQL-backed `@Persistence.PersistedQueueFactory` without running
/// migrations (Effect `PersistedQueue.layerStorageSql` parity).
///
/// Resolves `SqlClient::tag()` from the input `@Layer.Context`.
pub fn PersistedQueueSql::layer_storage_sql(
  table_name~ : String = "effect_queue",
  tag? : @Layer.ServiceTag[@Persistence.PersistedQueueFactory],
) -> @Layer.Layer[SqlError] {
  let resolved = tag.unwrap_or(@Persistence.PersistedQueueFactory::tag())
  @Layer.Layer::sync_outcome(resolved, ctx => {
    match ctx.get(SqlClient::tag()) {
      Some(client) =>
        Success(PersistedQueueSql::make_storage_sql(client, table_name~))
      None =>
        Failure(
          SqlError::unknown(
            "SqlClient service not found in Context",
            operation="PersistedQueueSql::layer_storage_sql",
          ),
        )
    }
  })
}

///|
/// Run SQL queue migrations and provide a SQL-backed
/// `@Persistence.PersistedQueueFactory` (Effect `PersistedQueue.layerStoreSql` parity).
///
/// Resolves `SqlClient::tag()` from the input `@Layer.Context`.
pub fn PersistedQueueSql::layer_store_sql(
  table_name~ : String = "effect_queue",
  tag? : @Layer.ServiceTag[@Persistence.PersistedQueueFactory],
) -> @Layer.Layer[MigrationError] {
  let resolved = tag.unwrap_or(@Persistence.PersistedQueueFactory::tag())
  @Layer.Layer::effect(resolved, async fn(ctx) {
    match ctx.get(SqlClient::tag()) {
      Some(client) => PersistedQueueSql::make_store_sql(client, table_name~)
      None =>
        Failure(
          MigrationError(
            kind=BadState,
            message="SqlClient service not found in Context",
            cause=None,
          ),
        )
    }
  })
}
