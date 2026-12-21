/// - **Overlay**: raii-async — Effect-v4 `Migrator`: ordered, transactional schema migrations recorded in a migrations table, with record and file-system loaders.

///|
/// The kind of a `MigrationError` (Effect `MigrationError.kind`).
#derive(Eq, @debug.Debug)
pub(all) enum MigrationErrorKind {
  BadState
  ImportError
  Failed
  Duplicates
  Locked
}

///|
/// Why migrating failed (Effect `MigrationError | SqlError`).
#derive(Eq, @debug.Debug)
pub(all) suberror MigrationError {
  /// A migrator failure of `kind`.
  MigrationError(
    kind~ : MigrationErrorKind,
    message~ : String,
    cause~ : String?,
  )
  /// A failure of the migrator's own SQL (the migrations table, its lock, ...).
  SqlFailed(SqlError)
}

///|
pub impl Show for MigrationError with fn output(self, logger) {
  match self {
    MigrationError(kind~, message~, cause~) => {
      logger.write_string(
        "MigrationError(\{@debug.to_string(kind)}): " + message,
      )
      if cause is Some(c) {
        logger.write_string(": " + c)
      }
    }
    SqlFailed(e) => logger.write_string("\{e}")
  }
}

///|
pub extend MigrationError with Show::{output, to_string}

///|
/// A migration's body: it runs inside the migration transaction on the client it is
/// given.
pub type MigrationRun = async (SqlClient) -> @Concurrent.Outcome[Unit, SqlError] noraise

///|
/// A migration found by a loader (Effect `ResolvedMigration`): its id, name, and
/// `load`, which produces its body (a failure is an `ImportError`).
pub(all) struct ResolvedMigration {
  id : Int32
  name : String
  load : async () -> @Concurrent.Outcome[MigrationRun, MigrationError] noraise
}

///|
/// Produces the available migrations, sorted by id (Effect `Loader`).
pub type MigrationLoader = async () -> @Concurrent.Outcome[
  Array[ResolvedMigration],
  MigrationError,
] noraise

///|
/// A migration recorded in the migrations table (Effect `Migration`).
#derive(Eq, @debug.Debug)
pub(all) struct Migration {
  id : Int32
  name : String
  created_at : SqlValue
}

///|
/// Runs migrations (Effect `Migrator.make(...)`). `dump_schema(client, path,
/// table)` writes a schema dump after migrations ran when `schema_directory` is set;
/// its failures are ignored.
pub struct Migrator {
  priv dump_schema : (async (SqlClient, String, String) -> @Concurrent.Outcome[
    Unit,
    MigrationError,
  ] noraise)?
}

///|
/// A migrator (Effect `Migrator.make`).
pub fn Migrator::make(
  dump_schema? : async (SqlClient, String, String) -> @Concurrent.Outcome[
    Unit,
    MigrationError,
  ] noraise,
) -> Migrator {
  { dump_schema, }
}

///|
/// Parses `"<digits>_<name>"`.
fn parse_migration_key(key : String) -> (Int32, String)? {
  let mut i = 0
  while i < key.length() &&
        key.code_unit_at(i) >= '0' &&
        key.code_unit_at(i) <= '9' {
    i += 1
  }
  if i == 0 || i > 9 || i >= key.length() || key.code_unit_at(i) != '_' {
    return None
  }
  let id = @string.parse_int(key.clamped_view(end=i)) catch { _ => return None }
  let name = key.clamped_view(start=i + 1).to_owned()
  if name == "" {
    None
  } else {
    Some((id, name))
  }
}

///|
fn sort_migrations(xs : Array[ResolvedMigration]) -> Array[ResolvedMigration] {
  let out = xs.copy()
  out.sort_by((a, b) => a.id.compare(b.id))
  out
}

///|
/// A loader over in-memory migrations keyed `"<id>_<name>"` (Effect
/// `Migrator.fromRecord`); keys of another shape are skipped.
pub fn from_record(
  migrations : ArrayView[(String, MigrationRun)],
) -> MigrationLoader {
  let resolved : Array[ResolvedMigration] = []
  for entry in migrations {
    match parse_migration_key(entry.0) {
      Some((id, name)) => {
        let run = entry.1
        resolved.push({ id, name, load: () => Success(run), })
      }
      None => ()
    }
  }
  let sorted = sort_migrations(resolved)
  () => Success(sorted)
}

///|
fn migrations_table_ddl(sql : SqlClient, table : String) -> Fragment {
  let t = identifier(table)
  sql.on_dialect_or_else(
    mssql=() => {
      let escaped_table = table.replace_all(old="'", new="''")
      literal("IF OBJECT_ID(N'") +
      literal(escaped_table) +
      literal("', N'U') IS NULL\n  CREATE TABLE ") +
      t +
      literal(
        " (\n    migration_id INT NOT NULL PRIMARY KEY,\n    name VARCHAR(255) NOT NULL,\n    created_at DATETIME NOT NULL DEFAULT GETDATE()\n  )",
      )
    },
    mysql=() => {
      literal("CREATE TABLE IF NOT EXISTS ") +
      t +
      literal(
        " (\n  migration_id INTEGER UNSIGNED NOT NULL,\n  created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,\n  name VARCHAR(255) NOT NULL,\n  PRIMARY KEY (migration_id)\n)",
      )
    },
    clickhouse=() => {
      literal("CREATE TABLE IF NOT EXISTS ") +
      t +
      literal(
        " (\n  migration_id Int32,\n  created_at DateTime DEFAULT now(),\n  name String\n) ENGINE = MergeTree\nORDER BY migration_id",
      )
    },
    pg=() => {
      literal("CREATE TABLE ") +
      t +
      literal(
        " (\n  migration_id integer primary key,\n  created_at timestamp with time zone not null default now(),\n  name text not null\n)",
      )
    },
    or_else=() => {
      literal("CREATE TABLE IF NOT EXISTS ") +
      t +
      literal(
        " (\n  migration_id integer PRIMARY KEY NOT NULL,\n  created_at datetime NOT NULL DEFAULT current_timestamp,\n  name VARCHAR(255) NOT NULL\n)",
      )
    },
  )
}

///|
async fn migrations_table_exists(
  sql : SqlClient,
  table : String,
) -> @Concurrent.Outcome[Bool, SqlError] noraise {
  // Match query quoting: to_regclass folds unquoted names to lowercase.
  let (quoted, _) = sql
    .statement(identifier(table))
    .compile(without_transform=true)
  sql
  .sql(["SELECT 1 AS found WHERE to_regclass(", ") IS NOT NULL"], [quoted])
  .without_transform()
  .map(rows => rows.length() > 0)
}

///|
fn int_of(v : SqlValue?) -> Int32? {
  match v {
    Some(Int(i)) => Some(i.to_int())
    Some(Text(s)) | Some(Numeric(s)) =>
      Some(@string.parse_int(s)) catch {
        _ => None
      }
    _ => None
  }
}

///|
/// The latest recorded migration, if any.
pub async fn latest_migration(
  sql : SqlClient,
  table~ : String = "effect_sql_migrations",
) -> @Concurrent.Outcome[Migration?, SqlError] noraise {
  sql
  .sql(
    [
      "SELECT migration_id, name, created_at FROM ", " ORDER BY migration_id DESC",
    ],
    [identifier(table)],
  )
  .without_transform()
  .map(rows => {
    guard rows.length() > 0 else { return None }
    let row = rows[0]
    match int_of(row.get("migration_id")) {
      Some(id) =>
        Some({
          id,
          name: match row.get("name") {
            Some(Text(n)) => n
            _ => ""
          },
          created_at: row.get("created_at").unwrap_or(Null),
        })
      None => None
    }
  })
}

///|
fn is_constraint_conflict(e : SqlError) -> Bool {
  match e.reason() {
    ConstraintError(_) | UniqueViolation(_, ..) => true
    _ => false
  }
}

///|
/// Runs the pending migrations from `loader` (Effect: the function `Migrator.make`
/// returns). Creates the migrations `table` if needed; then, in one transaction
/// (except on ClickHouse) and holding an exclusive lock on the table on PostgreSQL,
/// records and runs every migration newer than the latest recorded one, in id order.
/// Returns the ids and names that ran; another migrator holding the lock yields no
/// migrations instead of an error. Duplicate ids fail with `Duplicates`, loading
/// failures with `ImportError`, and a failing migration with `Failed` (rolling back
/// every migration of the run).
pub async fn Migrator::run(
  self : Migrator,
  sql : SqlClient,
  loader~ : MigrationLoader,
  table~ : String = "effect_sql_migrations",
  schema_directory? : String,
) -> @Concurrent.Outcome[Array[(Int32, String)], MigrationError] noraise {
  let lift = (e : SqlError) => SqlFailed(e)
  // Ensure the migrations table.
  let create = migrations_table_ddl(sql, table)
  let ensured : @Concurrent.Outcome[Unit, SqlError] = if sql.dialect() == Pg {
    match migrations_table_exists(sql, table) {
      Success(true) => Success(())
      Success(false) =>
        match sql.statement(create).execute() {
          Success(_) => Success(())
          Failure(e) =>
            // Lost a creation race: fine when the table exists now.
            match migrations_table_exists(sql, table) {
              Success(true) => Success(())
              _ => Failure(e)
            }
          other => relay(other)
        }
      other => relay(other)
    }
  } else {
    sql.statement(create).execute().map(_ => ())
  }
  match ensured {
    Success(_) => ()
    other => return relay(other).map_error(lift)
  }
  let transactional = sql.dialect() != Clickhouse &&
    sql.driver() != "cloudflare-d1" &&
    sql.driver() != "cloudflare-do-sqlite"
  let insert_rows = async fn(
    client : SqlClient,
    rows : Array[(Int32, String)],
  ) -> @Concurrent.Outcome[Unit, SqlError] noraise {
    client
    .statement(
      literal("INSERT INTO ") +
      identifier(table) +
      literal(" ") +
      insert(
        rows.map(r => {
          [("migration_id", Int(r.0.to_int64())), ("name", Text(r.1))]
        }),
      ),
    )
    .without_transform()
    .map(_ => ())
  }
  let body = async fn(
    tx : SqlClient,
  ) -> @Concurrent.Outcome[Array[(Int32, String)], MigrationError] noraise {
    if tx.dialect() == Pg {
      match
        tx
        .sql(["LOCK TABLE ", " IN ACCESS EXCLUSIVE MODE"], [identifier(table)])
        .execute() {
        Success(_) => ()
        other => return relay(other).map_error(lift)
      }
    }
    let latest = match latest_migration(tx, table~) {
      Success(m) => m
      other => return relay(other).map_error(lift)
    }
    let current = match guarded("Migrator.loader", () => loader()) {
      Success(xs) => xs
      other => return relay(other)
    }
    let seen : Map[Int32, Bool] = Map([])
    for m in current {
      if seen.contains(m.id) {
        return Failure(
          MigrationError(
            kind=Duplicates,
            message="Found duplicate migration id's",
            cause=None,
          ),
        )
      }
      seen[m.id] = true
    }
    let required : Array[(Int32, String, MigrationRun)] = []
    for m in current {
      if latest is Some(l) && m.id <= l.id {
        continue
      }
      match guarded("Migrator.load", () => (m.load)()) {
        Success(run) => required.push((m.id, m.name, run))
        Failure(e) => return Failure(e)
        Defect(d) =>
          return Failure(
            MigrationError(
              kind=ImportError,
              message="Could not import migration \"\{m.id}_\{m.name}\"",
              cause=Some(d.message),
            ),
          )
        other => return relay(other)
      }
    }
    // Rows recorded up front are only rolled back inside a transaction.
    if transactional && required.length() > 0 {
      match insert_rows(tx, required.map(r => (r.0, r.1))) {
        Success(_) => ()
        Failure(e) | FailureWithCleanup(e, _) =>
          return Failure(
            if is_constraint_conflict(e) {
              MigrationError(
                kind=Locked,
                message="Migrations already running",
                cause=None,
              )
            } else {
              SqlFailed(e)
            },
          )
        other => return relay(other).map_error(lift)
      }
    }
    for r in required {
      let (id, name, run) = r
      match guarded("Migrator.migration", () => run(tx)) {
        Success(_) => ()
        Failure(e) | FailureWithCleanup(e, _) =>
          return Failure(
            MigrationError(
              kind=Failed,
              message="Migration \"\{id}_\{name}\" failed",
              cause=Some(e.message()),
            ),
          )
        other => return relay(other).map_error(lift)
      }
      if !transactional {
        match insert_rows(tx, [(id, name)]) {
          Success(_) => ()
          other => return relay(other).map_error(lift)
        }
      }
    }
    Success(required.map(r => (r.0, r.1)))
  }
  let completed = if transactional {
    sql.with_transaction_lift(tx => body(tx), lift~)
  } else {
    body(sql)
  }
  let completed : @Concurrent.Outcome[Array[(Int32, String)], MigrationError] = match
    completed {
    Failure(MigrationError(kind=Locked, ..)) => Success([])
    other => other
  }
  match (completed, schema_directory, self.dump_schema) {
    (Success(ran), Some(dir), Some(dump)) if ran.length() > 0 => {
      let _ = guarded("Migrator.dumpSchema", () => {
        dump(sql, dir + "/_schema.sql", table)
      })
    }
    _ => ()
  }
  completed
}
