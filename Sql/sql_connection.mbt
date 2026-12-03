/// - **Overlay**: higher-order — Effect-v4 `SqlConnection`: the driver-facing record of execute, stream and batch functions a `SqlClient` runs statements on.

///|
/// Runs a statement on a connection; `prepare` selects the prepared (extended) path.
pub type SqlExecute = async (String, Array[SqlValue], Bool) -> @Concurrent.Outcome[
  SqlResult,
  SqlError,
] noraise

///|
/// Acquires a connection that stays leased until the given scope closes (Effect
/// `Acquirer`).
pub type SqlAcquirer = async (@Async.AsyncScope) -> @Concurrent.Outcome[
  SqlConnection,
  SqlError,
] noraise

///|
/// One database session (Effect `SqlConnection`). Drivers build it with
/// `SqlConnection::make`; the `SqlClient` compiles statements and calls it.
pub struct SqlConnection {
  priv execute_fn : SqlExecute
  priv stream_fn : ((String, Array[SqlValue]) -> @Stream.Stream[Row, SqlError])?
  priv batch_fn : (async (Array[(String, Array[SqlValue])]) -> @Concurrent.Outcome[
    Array[SqlResult],
    SqlError,
  ] noraise)?
  priv is_open_fn : () -> Bool
}

///|
/// Builds a connection from driver functions: `execute(sql, params, prepare)` runs
/// one statement; `execute_stream` streams rows (default: run `execute` and emit its
/// rows); `execute_batch` runs several statements in one round trip (default: one
/// after another); `is_open` reports whether the session is still usable (a closed
/// session is not rolled back).
pub fn SqlConnection::make(
  execute~ : SqlExecute,
  execute_stream? : (String, Array[SqlValue]) -> @Stream.Stream[Row, SqlError],
  execute_batch? : async (Array[(String, Array[SqlValue])]) -> @Concurrent.Outcome[
    Array[SqlResult],
    SqlError,
  ] noraise,
  is_open~ : () -> Bool = () => true,
) -> SqlConnection {
  {
    execute_fn: execute,
    stream_fn: execute_stream,
    batch_fn: execute_batch,
    is_open_fn: is_open,
  }
}

///|
/// Whether the session is still usable.
pub fn SqlConnection::is_open(self : SqlConnection) -> Bool {
  (self.is_open_fn)()
}

///|
/// Runs a statement (prepared unless `prepared` is false) and returns its full result
/// (Effect `executeRaw`).
pub async fn SqlConnection::execute_raw(
  self : SqlConnection,
  sql : String,
  params : ArrayView[SqlValue],
  prepared~ : Bool = true,
) -> @Concurrent.Outcome[SqlResult, SqlError] noraise {
  (self.execute_fn)(sql, params.to_owned(), prepared)
}

///|
/// Runs a prepared statement and returns its rows (Effect `execute`).
pub async fn SqlConnection::execute(
  self : SqlConnection,
  sql : String,
  params : ArrayView[SqlValue],
) -> @Concurrent.Outcome[Array[Row], SqlError] noraise {
  (self.execute_fn)(sql, params.to_owned(), true).map(r => r.rows)
}

///|
/// Runs a prepared statement and returns its rows as value arrays (Effect
/// `executeValues`).
pub async fn SqlConnection::execute_values(
  self : SqlConnection,
  sql : String,
  params : ArrayView[SqlValue],
) -> @Concurrent.Outcome[Array[Array[SqlValue]], SqlError] noraise {
  (self.execute_fn)(sql, params.to_owned(), true).map(r => r.values())
}

///|
/// Runs a statement without preparing it (Effect `executeUnprepared`). PostgreSQL
/// allows several `;`-separated statements here when `params` is empty.
pub async fn SqlConnection::execute_unprepared(
  self : SqlConnection,
  sql : String,
  params : ArrayView[SqlValue],
) -> @Concurrent.Outcome[Array[Row], SqlError] noraise {
  (self.execute_fn)(sql, params.to_owned(), false).map(r => r.rows)
}

///|
/// Unprepared variant of `execute_values` (Effect `executeValuesUnprepared`).
pub async fn SqlConnection::execute_values_unprepared(
  self : SqlConnection,
  sql : String,
  params : ArrayView[SqlValue],
) -> @Concurrent.Outcome[Array[Array[SqlValue]], SqlError] noraise {
  (self.execute_fn)(sql, params.to_owned(), false).map(r => r.values())
}

///|
/// Streams the rows of a statement (Effect `executeStream`).
pub fn SqlConnection::execute_stream(
  self : SqlConnection,
  sql : String,
  params : ArrayView[SqlValue],
) -> @Stream.Stream[Row, SqlError] {
  let owned = params.to_owned()
  match self.stream_fn {
    Some(f) => f(sql, owned)
    None =>
      @Stream.Stream::from_array_async(() => {
        (self.execute_fn)(sql, owned, true).map(r => r.rows)
      })
  }
}

///|
/// Runs several statements, in order, on this connection (Effect `executeBatch`).
pub async fn SqlConnection::execute_batch(
  self : SqlConnection,
  statements : ArrayView[(String, Array[SqlValue])],
) -> @Concurrent.Outcome[Array[SqlResult], SqlError] noraise {
  match self.batch_fn {
    Some(f) => f(statements.to_owned())
    None => {
      let out : Array[SqlResult] = []
      for st in statements {
        match (self.execute_fn)(st.0, st.1, true) {
          Success(r) => out.push(r)
          other => return relay(other)
        }
      }
      Success(out)
    }
  }
}

///|
/// Re-types a non-success outcome.
fn[A, B, E] relay(o : @Concurrent.Outcome[A, E]) -> @Concurrent.Outcome[B, E] {
  match o {
    Success(_) =>
      Defect({ message: "relay of a success", location: "Sql.relay", })
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Runs `f`, turning cancellation into `Interrupted` and a raised error into a defect.
async fn[A, E] guarded(
  label : String,
  f : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  match
    (@async.handle_cancellation(f) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: label + " raised: " + @debug.to_string(err),
            location: label,
          }),
        )
    }) {
    Some(o) => o
    None => Interrupted(UserRequested(label + " cancelled"))
  }
}

///|
/// Runs cleanup `f` shielded from cancellation.
async fn[A, E] shielded(
  label : String,
  f : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  @async.protect_from_cancel(f) catch {
    err =>
      Defect({
        message: label + " raised: " + @debug.to_string(err),
        location: label,
      })
  }
}
