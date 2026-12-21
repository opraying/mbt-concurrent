/// - **Overlay**: raii-async — Effect-v4 SQL `PersistedQueueStore` (`PersistedQueue.makeStorageSql`): the queue table statements of Effect 4.2.0 per dialect (offer, claim, complete, retry, fail, interrupt, lock refresh, expired-lock recovery, cleanup).

///|
priv struct PqHeld {
  sequence : SqlValue
  lock : String
}

///|
/// The SQL queue store of `PersistedQueueSql` (Effect `PersistedQueue.makeStorageSql`'s
/// store): it runs Effect 4.2.0's statements against the queue table that
/// `PersistedQueueSql::migrations_sql` creates, per dialect (pg, mysql, mssql, and
/// sqlite for any other dialect), so workers on several processes or hosts share
/// one queue and can run next to Effect workers on the same table.
///
/// - `offer` inserts a pending row (ignoring a duplicate id); a delayed offer sets
///   `visible_at` from the database clock, rounded up to whole seconds. An
///   `UntilExecuted` offer of a completed or failed custom id replaces that row.
/// - `poll` claims the oldest visible pending row with fewer than `max_attempts`
///   attempts under a fresh random lock, counting the attempt.
/// - A claim settles as completed, retried (`visible_at` pushed back), failed (with
///   `last_failure`) or released (attempt uncounted), always matching the claim's lock.
/// - `refresh_locks` renews the locks this store holds; `fail_expired` marks rows that
///   exhausted their attempts and whose lock expired as failed. `poll` runs both every
///   `lock_refresh_interval` (Effect runs them on background fibers); call
///   `refresh_locks` yourself if a handler can outlive `lock_expiration` without polls.
/// - `cleanup` deletes completed (and optionally failed) rows older than a time to live,
///   1000 rows per statement.
///
/// Settlements run once and are not retried (Effect retries them with a backoff
/// until the lock would expire).
pub struct PersistedQueueSqlStore {
  priv sql : SqlClient
  priv table_name : String
  priv poll_interval : @Concurrent.Duration
  priv lock_refresh_ms : Int64
  priv lock_expiration : @Concurrent.Duration
  priv clock : @Concurrent.Clock
  priv next_lock : () -> String
  priv held : Array[PqHeld]
  priv fail_expired_due : Map[String, Int64]
  priv mut refresh_due_ms : Int64
}

///|
fn pq_default_lock_generator() -> () -> String {
  match @Crypto.SecureRandom::system() {
    Success(r) => () => r.uuid_v4()
    _ => {
      let r = @Concurrent.Random::make()
      () => r.uuid_v4()
    }
  }
}

///|
fn pq_at_least_1ms(d : @Concurrent.Duration) -> @Concurrent.Duration {
  if d.is_less_than(@Concurrent.Duration::millis(1L)) {
    @Concurrent.Duration::millis(1L)
  } else {
    d
  }
}

///|
/// Build the SQL queue store on `client` (without running migrations). Durations are
/// raised to at least 1 ms. `clock` (default: the host clock) schedules the lock
/// refresh and expired-lock recovery that `poll` runs; `lock_generator` (default: a
/// random UUID v4) names each claim.
pub fn PersistedQueueSqlStore::new(
  client : SqlClient,
  table_name~ : String = "effect_queue",
  poll_interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(1L),
  lock_refresh_interval~ : @Concurrent.Duration = @Concurrent.Duration::seconds(
    30L,
  ),
  lock_expiration~ : @Concurrent.Duration = @Concurrent.Duration::minutes(2L),
  clock? : @Concurrent.Clock,
  lock_generator? : () -> String,
) -> PersistedQueueSqlStore {
  let clock = match clock {
    Some(c) => c
    None => @Async.AsyncClock::live().as_clock()
  }
  let refresh_ms = pq_at_least_1ms(lock_refresh_interval)
    .to_millis()
    .unwrap_or(30000L)
  {
    sql: client.without_transforms(),
    table_name,
    poll_interval: pq_at_least_1ms(poll_interval),
    lock_refresh_ms: refresh_ms,
    lock_expiration: pq_at_least_1ms(lock_expiration),
    clock,
    next_lock: lock_generator.unwrap_or(pq_default_lock_generator()),
    held: [],
    fail_expired_due: Map([]),
    refresh_due_ms: clock.now_ms() + refresh_ms,
  }
}

///|
/// Whole seconds of `d`, rounded up (Effect `Math.ceil(Duration.toSeconds(d))`).
fn pq_ceil_seconds(d : @Concurrent.Duration) -> Int64 {
  match d.to_nanos() {
    None => 9_223_372_036L
    Some(ns) => if ns <= 0L { 0L } else { (ns - 1L) / 1_000_000_000L + 1L }
  }
}

///|
fn pq_now(sql : SqlClient) -> Fragment {
  sql.on_dialect_or_else(
    mssql=() => literal("SYSDATETIME()"),
    mysql=() => literal("NOW()"),
    pg=() => literal("NOW()"),
    or_else=() => literal("CURRENT_TIMESTAMP"),
  )
}

///|
fn pq_seconds_offset(sql : SqlClient, seconds : Int64) -> Fragment {
  let s = seconds.to_string()
  let now = pq_now(sql)
  sql.on_dialect_or_else(
    pg=() => now + literal(" + INTERVAL '\{s} seconds'"),
    mysql=() => literal("DATE_ADD(") + now + literal(", INTERVAL \{s} SECOND)"),
    mssql=() => literal("DATEADD(SECOND, \{s}, ") + now + literal(")"),
    or_else=() => literal("datetime(") + now + literal(", '\{s} seconds')"),
  )
}

///|
fn pq_seconds_ago(sql : SqlClient, d : @Concurrent.Duration) -> Fragment {
  pq_seconds_offset(sql, -pq_ceil_seconds(d))
}

///|
fn pq_sqlite_offset(seconds : Int64) -> Fragment {
  literal("strftime('%Y-%m-%d %H:%M:%f', 'now', '\{seconds} seconds')")
}

///|
/// Deadline for a delayed offer or a retry, never before the delay elapses.
fn pq_visible_after(sql : SqlClient, delay : @Concurrent.Duration) -> Fragment {
  let seconds = pq_ceil_seconds(delay)
  sql.on_dialect_or_else(
    pg=() => literal("clock_timestamp() + INTERVAL '\{seconds} seconds'"),
    mysql=() => pq_seconds_offset(sql, seconds + 1L),
    mssql=() => pq_seconds_offset(sql, seconds),
    or_else=() => pq_sqlite_offset(seconds),
  )
}

///|
fn pq_wrap_string(sql : SqlClient, s : String) -> String {
  sql.on_dialect_or_else(mssql=() => "N'\{s}'", or_else=() => "'\{s}'")
}

///|
/// SQL Server identifier escaping, as the SQL Server compiler does it.
fn pq_mssql_escape(name : String) -> String {
  "[" +
  name.replace_all(old="]", new="]]").replace_all(old=".", new="].[") +
  "]"
}

///|
fn pq_sql_error(context : String, err : SqlError) -> @Persistence.StoreError {
  @Persistence.StoreError::BackendError("\{context}: \{err.message()}")
}

///|
fn[A] pq_store_outcome(
  context : String,
  out : @Concurrent.Outcome[A, SqlError],
) -> @Concurrent.Outcome[A, @Persistence.StoreError] {
  match out {
    Success(a) => Success(a)
    Failure(e) => Failure(pq_sql_error(context, e))
    FailureWithCleanup(e, cs) =>
      FailureWithCleanup(pq_sql_error(context, e), cs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
    Defect(d) => Defect(d)
  }
}

///|
fn[A, B] pq_bail(
  out : @Concurrent.Outcome[A, SqlError],
) -> @Concurrent.Outcome[B, SqlError] {
  match out {
    Success(_) =>
      Defect({ message: "unreachable", location: "PersistedQueueSql", })
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
    Defect(d) => Defect(d)
  }
}

///|
fn pq_offer_statement(
  sql : SqlClient,
  table_name : String,
  offer : @Persistence.PersistedQueueOffer,
) -> Statement {
  let tbl = identifier(table_name)
  let now = pq_now(sql)
  let visible = match offer.delay {
    Some(d) => pq_visible_after(sql, d)
    None => now
  }
  let columns = " (id, queue_name, element, state, attempts, visible_at, created_at, updated_at) VALUES ("
  let values = param(offer.id) +
    literal(", ") +
    param(offer.name) +
    literal(", ") +
    param(offer.element) +
    literal(", 'pending', 0, ") +
    visible +
    literal(", ") +
    now +
    literal(", ") +
    now +
    literal(")")
  sql.statement(
    sql.on_dialect_or_else(
      pg=() => {
        literal("INSERT INTO ") +
        tbl +
        literal(columns) +
        values +
        literal(" ON CONFLICT (id, queue_name) DO NOTHING")
      },
      mysql=() => {
        literal("INSERT IGNORE INTO ") + tbl + literal(columns) + values
      },
      // Avoids MERGE WITH (HOLDLOCK), whose range locks deadlock concurrent offers;
      // a duplicate inserted after the check (2601/2627) is swallowed without dooming
      // the caller's transaction (Effect's statement, verbatim).
      mssql=() => {
        let table = pq_mssql_escape(table_name)
        let index = pq_mssql_escape("idx_\{table_name}_id")
        let offer_sql = "\n        SET XACT_ABORT OFF;\n        BEGIN TRY\n          IF NOT EXISTS (\n            SELECT 1 FROM \{table} WITH (READCOMMITTEDLOCK, FORCESEEK, INDEX(\{index}))\n            WHERE id = @id AND queue_name = @name\n          )\n            INSERT INTO \{table} (id, queue_name, element, state, attempts, visible_at, created_at, updated_at)\n            VALUES (@id, @name, @element, 'pending', 0, @visible_at, SYSDATETIME(), SYSDATETIME());\n        END TRY\n        BEGIN CATCH\n          IF ERROR_NUMBER() NOT IN (2601, 2627) OR XACT_STATE() = -1\n          BEGIN\n            IF @xact_abort <> 0 SET XACT_ABORT ON;\n            THROW;\n          END\n        END CATCH"
        literal("DECLARE @visible_at DATETIME2 = ") +
        visible +
        literal(
          "; DECLARE @xact_abort INT = @@OPTIONS & 16384; EXEC sp_executesql ",
        ) +
        param(offer_sql) +
        literal(
          ", N'@id NVARCHAR(MAX), @name NVARCHAR(MAX), @element NVARCHAR(MAX), @visible_at DATETIME2, @xact_abort INT', @id = ",
        ) +
        param(offer.id) +
        literal(", @name = ") +
        param(offer.name) +
        literal(", @element = ") +
        param(offer.element) +
        literal(", @visible_at = @visible_at, @xact_abort = @xact_abort;")
      },
      or_else=() => {
        literal("INSERT OR IGNORE INTO ") + tbl + literal(columns) + values
      },
    ),
  )
}

///|
/// Store `offer` (Effect `PersistedQueueStore.offer`). A duplicate id is ignored,
/// unless the offer is `UntilExecuted` with a custom id and that id has completed or
/// failed: then the old row is deleted and the offer inserted in one transaction.
pub async fn PersistedQueueSqlStore::offer(
  self : PersistedQueueSqlStore,
  offer : @Persistence.PersistedQueueOffer,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  let sql = self.sql
  let tbl = identifier(self.table_name)
  let out : @Concurrent.Outcome[Unit, SqlError] = if offer.deduplicate
    is UntilExecuted &&
    offer.is_custom_id {
    // A plain read keeps new ids lock-free; the delete re-checks the state and
    // shares a transaction with the insert.
    let found = sql
      .statement(
        literal("SELECT sequence FROM ") +
        tbl +
        literal(" WHERE id = ") +
        param(offer.id) +
        literal(" AND queue_name = ") +
        param(offer.name) +
        literal(" AND state IN ('completed', 'failed')"),
      )
      .execute()
    match found {
      Success(rows) =>
        if rows.is_empty() {
          pq_offer_statement(sql, self.table_name, offer).execute().map(_ => ())
        } else {
          let sequence = rows[0].get("sequence").unwrap_or(Null)
          sql.with_transaction(async fn(tx) {
            match
              tx
              .statement(
                literal("DELETE FROM ") +
                tbl +
                literal(" WHERE sequence = ") +
                param(sequence) +
                literal(" AND state IN ('completed', 'failed')"),
              )
              .execute() {
              Success(_) =>
                pq_offer_statement(tx, self.table_name, offer)
                .execute()
                .map(_ => ())
              other => pq_bail(other)
            }
          })
        }
      other => pq_bail(other)
    }
  } else {
    pq_offer_statement(sql, self.table_name, offer).execute().map(_ => ())
  }
  pq_store_outcome("Failed to offer element to persisted queue", out)
}

///|
fn pq_int(v : SqlValue?) -> Int32 {
  match v {
    Some(Int(n)) => n.to_int()
    Some(Double(d)) => d.to_int()
    Some(Numeric(s)) | Some(Text(s)) => pq_parse_int(s)
    Some(Bool(b)) => if b { 1 } else { 0 }
    _ => 0
  }
}

///|
fn pq_parse_int(s : String) -> Int32 {
  let mut n = 0
  let mut sign = 1
  for i, c in s {
    if i == 0 && c == '-' {
      sign = -1
    } else if c >= '0' && c <= '9' {
      n = n * 10 + (c.to_int() - '0'.to_int())
    } else {
      break
    }
  }
  sign * n
}

///|
fn pq_text(v : SqlValue?) -> String {
  match v {
    Some(Text(s)) | Some(Numeric(s)) | Some(Uuid(s)) => s
    Some(Int(n)) => n.to_string()
    Some(Json(j)) => j.stringify()
    Some(Bytes(b)) => @utf8.decode(b) catch { _ => "" }
    _ => ""
  }
}

///|
fn pq_sequence_literal(v : SqlValue) -> String {
  match v {
    Int(n) => n.to_string()
    Double(d) => d.to_int64().to_string()
    Text(s) | Numeric(s) => s
    other => other.to_string()
  }
}

///|
fn PersistedQueueSqlStore::poll_statement(
  self : PersistedQueueSqlStore,
  name : String,
  max_attempts : Int32,
  lock_sql : String,
) -> Fragment {
  let sql = self.sql
  let tbl = identifier(self.table_name)
  let now = pq_now(sql)
  let expires = pq_seconds_ago(sql, self.lock_expiration)
  let visible_check = sql.on_dialect_or_else(
    pg=() => now,
    mysql=() => now,
    mssql=() => now,
    or_else=() => pq_sqlite_offset(0L),
  )
  let filter = literal(" WHERE queue_name = ") +
    param(name) +
    literal(" AND state = 'pending' AND attempts < ") +
    param(max_attempts) +
    literal(" AND visible_at <= ") +
    visible_check +
    literal(" AND (acquired_at IS NULL OR acquired_at < ") +
    expires +
    literal(") ORDER BY visible_at ASC, sequence ASC")
  sql.on_dialect_or_else(
    pg=() => {
      literal("WITH cte AS ( UPDATE ") +
      tbl +
      literal(" SET acquired_at = ") +
      now +
      literal(", acquired_by = \{lock_sql}, attempts = attempts + 1") +
      literal(" WHERE sequence IN ( SELECT sequence FROM ") +
      tbl +
      filter +
      literal(
        " FOR UPDATE SKIP LOCKED LIMIT 1 ) RETURNING sequence, id, element, attempts, visible_at ) SELECT sequence, id, element, attempts FROM cte ORDER BY visible_at ASC, sequence ASC",
      )
    },
    mysql=() => {
      literal("SELECT sequence, id, element, attempts FROM ") +
      tbl +
      literal(" q") +
      filter +
      literal(" LIMIT 1 FOR UPDATE SKIP LOCKED")
    },
    // READPAST skips rows locked by another claim or a settlement.
    mssql=() => {
      literal("WITH cte AS ( SELECT TOP 1 sequence FROM ") +
      tbl +
      literal(" WITH (UPDLOCK, READPAST, ROWLOCK)") +
      filter +
      literal(" ) UPDATE q SET acquired_at = ") +
      now +
      literal(
        ", acquired_by = \{lock_sql}, attempts = q.attempts + 1 OUTPUT inserted.sequence, inserted.id, inserted.element, inserted.attempts FROM ",
      ) +
      tbl +
      literal(" AS q INNER JOIN cte ON q.sequence = cte.sequence")
    },
    or_else=() => {
      literal("UPDATE ") +
      tbl +
      literal(" SET acquired_at = ") +
      now +
      literal(", acquired_by = \{lock_sql}, attempts = attempts + 1") +
      literal(" WHERE sequence IN ( SELECT sequence FROM ") +
      tbl +
      filter +
      literal(" LIMIT 1 ) RETURNING sequence, id, element, attempts")
    },
  )
}

///|
/// Run the periodic maintenance that is due: `fail_expired` for queue `name` and
/// `refresh_locks`, each every `lock_refresh_interval` (the first run one interval
/// after the store was built or the queue first polled).
async fn PersistedQueueSqlStore::maintain(
  self : PersistedQueueSqlStore,
  name : String,
  max_attempts : Int32,
) -> @Concurrent.Outcome[Unit, SqlError] noraise {
  let now = self.clock.now_ms()
  match self.fail_expired_due.get(name) {
    None => self.fail_expired_due[name] = now + self.lock_refresh_ms
    Some(due) =>
      if now >= due {
        self.fail_expired_due[name] = now + self.lock_refresh_ms
        match self.fail_expired(name, max_attempts~) {
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
          Success(_) | Failure(_) | FailureWithCleanup(_, _) => ()
        }
      }
  }
  if now >= self.refresh_due_ms {
    self.refresh_due_ms = now + self.lock_refresh_ms
    match self.refresh_locks() {
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
      Success(_) | Failure(_) | FailureWithCleanup(_, _) => ()
    }
  }
  Success(())
}

///|
/// Claim the oldest visible pending element of queue `name` with fewer than
/// `max_attempts` attempts, without waiting (`None` when there is none). Runs due
/// maintenance first (see `PersistedQueueSqlStore`).
pub async fn PersistedQueueSqlStore::poll(
  self : PersistedQueueSqlStore,
  name : String,
  max_attempts~ : Int32,
  retry_delay~ : (Int32) -> @Concurrent.Duration = @Persistence.persisted_queue_default_retry_delay,
) -> @Concurrent.Outcome[
  @Persistence.PersistedQueueClaim?,
  @Persistence.StoreError,
] noraise {
  match self.maintain(name, max_attempts) {
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
    Defect(d) => return Defect(d)
    Success(_) | Failure(_) | FailureWithCleanup(_, _) => ()
  }
  let lock = (self.next_lock)()
  let lock_sql = pq_wrap_string(self.sql, lock)
  let frag = self.poll_statement(name, max_attempts, lock_sql)
  let is_mysql = self.sql.dialect() is Mysql
  let rows_out : @Concurrent.Outcome[Array[Row], SqlError] = if is_mysql {
    self.sql.with_transaction(async fn(tx) {
      match tx.statement(frag).execute() {
        Success(rows) => {
          if rows.is_empty() {
            return Success(rows)
          }
          let sequences = rows.map(r => {
            pq_sequence_literal(r.get("sequence").unwrap_or(Null))
          })
          match
            tx
            .statement(
              literal("UPDATE ") +
              identifier(self.table_name) +
              literal(" SET acquired_at = ") +
              pq_now(tx) +
              literal(
                ", acquired_by = \{lock_sql}, attempts = attempts + 1 WHERE sequence IN (\{sequences.join(",")})",
              ),
            )
            .unprepared() {
            Success(_) => Success(rows)
            other => pq_bail(other)
          }
        }
        other => other
      }
    })
  } else {
    self.sql.statement(frag).execute()
  }
  let rows = match
    pq_store_outcome("Failed to take from persisted queue", rows_out) {
    Success(rows) => rows
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, cs) => return FailureWithCleanup(e, cs)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
    Defect(d) => return Defect(d)
  }
  guard rows.get(0) is Some(row) else { return Success(None) }
  let sequence = row.get("sequence").unwrap_or(Null)
  // mysql selects before it counts the attempt
  let attempts = pq_int(row.get("attempts")) + (if is_mysql { 1 } else { 0 })
  let held : PqHeld = { sequence, lock, }
  self.held.push(held)
  Success(
    Some(
      @Persistence.PersistedQueueClaim::new(
        id=pq_text(row.get("id")),
        attempts~,
        element=pq_text(row.get("element")),
        settle=async fn(settlement) noraise {
          self.settle(held, attempts, max_attempts, retry_delay, settlement)
        },
      ),
    ),
  )
}

///|
async fn PersistedQueueSqlStore::settle(
  self : PersistedQueueSqlStore,
  held : PqHeld,
  attempts : Int32,
  max_attempts : Int32,
  retry_delay : (Int32) -> @Concurrent.Duration,
  settlement : @Persistence.PersistedQueueSettlement,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  defer (match self.held.search_by(h => physical_equal(h, held)) {
    Some(i) => ignore(self.held.remove(i))
    None => ()
  })
  let sql = self.sql
  let now = pq_now(sql)
  let set_clause = match settlement {
    Completed =>
      literal(", updated_at = ") + now + literal(", state = 'completed'")
    DeadLettered(cause) =>
      literal(", updated_at = ") +
      now +
      literal(", state = 'failed', last_failure = ") +
      param(cause)
    Failed(cause, ..) if attempts >= max_attempts =>
      literal(", updated_at = ") +
      now +
      literal(", state = 'failed', last_failure = ") +
      param(cause)
    Failed(cause, delay~) =>
      literal(", updated_at = ") +
      now +
      literal(", visible_at = ") +
      pq_visible_after(sql, delay.unwrap_or(retry_delay(attempts))) +
      literal(", last_failure = ") +
      param(cause)
    Released => literal(", attempts = attempts - 1")
  }
  let out = sql
    .statement(
      literal("UPDATE ") +
      identifier(self.table_name) +
      literal(" SET acquired_at = NULL, acquired_by = NULL") +
      set_clause +
      literal(" WHERE sequence = ") +
      param(held.sequence) +
      literal(" AND acquired_by = \{pq_wrap_string(sql, held.lock)}"),
    )
    .execute()
  pq_store_outcome("Failed to settle persisted queue element", out).map(_ => ())
}

///|
/// Renew the locks of every element this store has claimed and not settled yet
/// (Effect's lock refresh fiber).
pub async fn PersistedQueueSqlStore::refresh_locks(
  self : PersistedQueueSqlStore,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  if self.held.is_empty() {
    return Success(())
  }
  let sequences : Array[String] = []
  let locks : Array[String] = []
  for h in self.held {
    let s = pq_sequence_literal(h.sequence)
    if !sequences.contains(s) {
      sequences.push(s)
    }
    let l = pq_wrap_string(self.sql, h.lock)
    if !locks.contains(l) {
      locks.push(l)
    }
  }
  let out = self.sql
    .statement(
      literal("UPDATE ") +
      identifier(self.table_name) +
      literal(" SET acquired_at = ") +
      pq_now(self.sql) +
      literal(
        " WHERE sequence IN (\{sequences.join(",")}) AND acquired_by IN (\{locks.join(",")})",
      ),
    )
    .execute()
  pq_store_outcome("Failed to refresh persisted queue locks", out).map(_ => ())
}

///|
/// Mark the pending rows of queue `name` that exhausted `max_attempts` and whose lock
/// expired (a worker crashed on the final attempt) as failed.
pub async fn PersistedQueueSqlStore::fail_expired(
  self : PersistedQueueSqlStore,
  name : String,
  max_attempts~ : Int32,
) -> @Concurrent.Outcome[Unit, @Persistence.StoreError] noraise {
  let sql = self.sql
  let out = sql
    .statement(
      literal("UPDATE ") +
      identifier(self.table_name) +
      literal(
        " SET state = 'failed', acquired_at = NULL, acquired_by = NULL, updated_at = ",
      ) +
      pq_now(sql) +
      literal(
        ", last_failure = COALESCE(last_failure, 'Lock expired after final attempt') WHERE queue_name = ",
      ) +
      param(name) +
      literal(" AND state = 'pending' AND attempts >= ") +
      param(max_attempts) +
      literal(" AND (acquired_at IS NULL OR acquired_at < ") +
      pq_seconds_ago(sql, self.lock_expiration) +
      literal(")"),
    )
    .execute()
  pq_store_outcome("Failed to fail expired persisted queue elements", out).map(_ => {
    ()
  })
}

///|
const PQ_CLEANUP_BATCH : Int32 = 1000

///|
async fn PersistedQueueSqlStore::cleanup_batch(
  self : PersistedQueueSqlStore,
  state : String,
  ttl : @Concurrent.Duration,
) -> @Concurrent.Outcome[Int32, SqlError] noraise {
  let sql = self.sql
  let tbl = identifier(self.table_name)
  let ago = pq_seconds_ago(sql, ttl)
  let filter = literal(" WHERE state = ") +
    param(state) +
    literal(" AND updated_at <= ") +
    ago
  match sql.dialect() {
    Pg =>
      sql
      .statement(
        literal("WITH deleted_entries AS ( DELETE FROM ") +
        tbl +
        literal(" WHERE sequence IN ( SELECT sequence FROM ") +
        tbl +
        filter +
        literal(
          " LIMIT \{PQ_CLEANUP_BATCH} ) RETURNING 1 ) SELECT COUNT(*)::INT AS count FROM deleted_entries",
        ),
      )
      .execute()
      .map(rows => pq_int(rows.get(0).bind(r => r.get("count"))))
    Mysql => {
      // DELETE ... LIMIT and ROW_COUNT() on one reserved connection
      let (stmt, params) = sql
        .statement(
          literal("DELETE FROM ") +
          tbl +
          filter +
          literal(" LIMIT \{PQ_CLEANUP_BATCH}"),
        )
        .compile()
      let (out, _) = @Async.with_async_scope(Sequential, 5000, async fn(scope) {
        let conn = match sql.reserve(scope) {
          Success(c) => c
          other => return pq_bail(other)
        }
        match conn.execute(stmt, params[:]) {
          Success(_) => ()
          other => return pq_bail(other)
        }
        conn
        .execute_values("SELECT ROW_COUNT()", [])
        .map(rows => {
          match rows.get(0).bind(r => r.get(0)) {
            Some(v) => pq_int(Some(v))
            None => 0
          }
        })
      })
      out
    }
    Mssql =>
      sql
      .statement(
        literal("DELETE TOP (\{PQ_CLEANUP_BATCH}) FROM ") +
        tbl +
        literal(" OUTPUT DELETED.sequence") +
        filter,
      )
      .execute()
      .map(rows => rows.length())
    _ =>
      sql
      .statement(
        literal("DELETE FROM ") +
        tbl +
        literal(" WHERE sequence IN ( SELECT sequence FROM ") +
        tbl +
        filter +
        literal(" LIMIT \{PQ_CLEANUP_BATCH} ) RETURNING 1 AS deleted"),
      )
      .execute()
      .map(rows => rows.length())
  }
}

///|
/// Delete completed rows older than `time_to_live` (when given) and failed rows older
/// than `failed_time_to_live` (when given), 1000 per statement until a batch comes back
/// short; returns how many rows were deleted (Effect `PersistedQueueStore.cleanup`).
pub async fn PersistedQueueSqlStore::cleanup(
  self : PersistedQueueSqlStore,
  time_to_live? : @Concurrent.Duration,
  failed_time_to_live? : @Concurrent.Duration,
) -> @Concurrent.Outcome[Int32, @Persistence.StoreError] noraise {
  let mut total = 0
  for pair in [("completed", time_to_live), ("failed", failed_time_to_live)] {
    guard pair.1 is Some(ttl) else { continue }
    for ;; {
      match
        pq_store_outcome(
          "Failed to clean up persisted queue",
          self.cleanup_batch(pair.0, ttl),
        ) {
        Success(n) => {
          total = total + n
          if n != PQ_CLEANUP_BATCH {
            break
          }
        }
        Failure(e) => return Failure(e)
        FailureWithCleanup(e, cs) => return FailureWithCleanup(e, cs)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
        Defect(d) => return Defect(d)
      }
    }
  }
  Success(total)
}

///|
/// This store as a `@Persistence.PersistedQueueStore` (for
/// `@Persistence.PersistedQueue::make_factory_from_store` and
/// `@Persistence.PersistedQueue::from_store`).
pub fn PersistedQueueSqlStore::to_store(
  self : PersistedQueueSqlStore,
) -> @Persistence.PersistedQueueStore {
  @Persistence.PersistedQueueStore::new(
    offer=async fn(o) noraise { self.offer(o) },
    poll=async fn(name, max_attempts, retry_delay) noraise {
      self.poll(name, max_attempts~, retry_delay~)
    },
    cleanup=async fn(ttl, failed_ttl) noraise {
      self.cleanup(time_to_live?=ttl, failed_time_to_live?=failed_ttl)
    },
    poll_interval=self.poll_interval,
  )
}
