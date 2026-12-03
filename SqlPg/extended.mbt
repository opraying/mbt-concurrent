/// - **Overlay**: raii-async — extended-query pipelines on one session: raw text values (Effect `queryTextValues`) and batches sent in one round trip (Effect `batch`).

///|
/// The result of `query_text_values` (Effect `PgConnection.TextResult`): the command,
/// the affected row count, the fields, and positional rows of raw PostgreSQL text
/// values (`None` for NULL), bypassing every codec and row transform.
#derive(Eq, @debug.Debug)
pub(all) struct PgTextResult {
  command : String
  rows_affected : Int64
  fields : Array[@Sql.Column]
  values : Array[Array[String?]]
}

///|
/// Answers a COPY FROM STDIN started by an extended-query pipeline with CopyFail and
/// Sync (the server ignores the pipelined Sync while copying).
async fn PgConnection::refuse_copy_in(
  self : PgConnection,
) -> @Concurrent.Outcome[Unit, @Sql.SqlError] noraise {
  self.send(
    concat([
      copy_fail_message("COPY FROM STDIN needs PgConnection::copy_from"),
      encode_sync(),
    ]),
  )
}

///|
/// Runs one statement with every result column in text format and returns the raw
/// text values (Effect `queryTextValues`), bounded by `max_result_rows` and
/// `max_result_bytes`. It uses the unnamed statement, so nothing is cached.
pub async fn PgConnection::query_text_values(
  self : PgConnection,
  sql : String,
  params : ArrayView[@Sql.SqlValue],
) -> @Concurrent.Outcome[PgTextResult, @Sql.SqlError] noraise {
  let params = params.to_owned()
  self.locked(() => {
    let message = concat([
      encode_parse("", sql, []),
      encode_bind("", "", encode_params(params), []),
      encode_describe(b'P', ""),
      encode_execute("", 0),
      encode_sync(),
    ]) catch {
      e => return Failure(e)
    }
    match self.send(message) {
      Success(_) => ()
      other => return relay(other)
    }
    let mut result : PgTextResult = {
      command: "",
      rows_affected: 0L,
      fields: [],
      values: [],
    }
    let mut error : @Sql.SqlError? = None
    let mut bytes = 0
    while true {
      match self.receive() {
        Success(msg) =>
          match msg {
            ParseComplete | BindComplete | NoData | PortalSuspended => ()
            RowDescription(fields) =>
              result = {
                ..result,
                fields: fields.map(f => { name: f.name, type_id: f.type_oid, }),
              }
            DataRow(values) =>
              if error is None {
                for v in values {
                  if v is Some(b) {
                    bytes += b.length()
                  }
                }
                if result.values.length() >= self.config.max_result_rows {
                  error = Some(
                    @Sql.SqlError::unknown(
                      "result exceeds max_result_rows (\{self.config.max_result_rows})",
                      operation="execute",
                    ),
                  )
                } else if bytes > self.config.max_result_bytes {
                  error = Some(
                    @Sql.SqlError::unknown(
                      "result exceeds max_result_bytes (\{self.config.max_result_bytes})",
                      operation="execute",
                    ),
                  )
                } else {
                  result.values.push(
                    values.map(v => v.map(b => @utf8.decode_lossy(b))),
                  )
                }
              }
            CommandComplete(tag~) => {
              let (command, rows_affected) = parse_command_tag(tag)
              result = { ..result, command, rows_affected, }
            }
            EmptyQueryResponse => ()
            ErrorResponse(fields) =>
              if error is None {
                error = Some(error_from_fields(fields))
              }
            CopyInResponse(..) =>
              match self.refuse_copy_in() {
                Success(_) => ()
                other => return relay(other)
              }
            CopyOutResponse(..) | CopyData(_) | CopyDone =>
              if error is None {
                error = Some(
                  copy_error("COPY TO STDOUT needs PgConnection::copy_to"),
                )
              }
            ReadyForQuery(status~) => {
              self.tx_status = status
              return match error {
                Some(e) => Failure(e)
                None => Success(result)
              }
            }
            other => {
              self.broken = true
              self.socket.close()
              return Failure(
                protocol_error("unexpected message: \{@debug.to_string(other)}"),
              )
            }
          }
        other => return relay(other)
      }
    }
    Failure(closed_error())
  })
}

///|
/// Runs `statements` in one round trip (Effect `PgConnection.batch`): each is parsed
/// as the unnamed statement, bound with text parameters, described and executed, and
/// one Sync ends the pipeline. Results come back in text format, one per statement.
/// Outside an explicit transaction the pipeline is one implicit transaction: the
/// first error fails the batch and undoes the statements before it.
pub async fn PgConnection::execute_batch(
  self : PgConnection,
  statements : ArrayView[(String, Array[@Sql.SqlValue])],
) -> @Concurrent.Outcome[Array[@Sql.SqlResult], @Sql.SqlError] noraise {
  if statements.length() == 0 {
    return Success([])
  }
  let statements = statements.to_owned()
  self.locked(() => {
    let parts : Array[Bytes] = []
    try {
      for st in statements {
        parts.push(encode_parse("", st.0, []))
        parts.push(encode_bind("", "", encode_params(st.1), []))
        parts.push(encode_describe(b'P', ""))
        parts.push(encode_execute("", 0))
      }
      parts.push(encode_sync())
    } catch {
      e => return Failure(e)
    }
    match self.send(concat(parts)) {
      Success(_) => ()
      other => return relay(other)
    }
    let results : Array[@Sql.SqlResult] = []
    let collector = Collector::new(self.config)
    let mut error : @Sql.SqlError? = None
    while true {
      match self.receive() {
        Success(msg) =>
          match msg {
            ParseComplete | BindComplete | PortalSuspended => ()
            NoData => collector.describe([], [])
            RowDescription(fields) =>
              collector.describe(fields, fields.map(_ => 0))
            DataRow(values) => collector.push(values)
            CommandComplete(tag~) => {
              results.push(collector.result(tag))
              if error is None && collector.error is Some(e) {
                error = Some(e)
              }
              collector.describe([], [])
            }
            EmptyQueryResponse => results.push(@Sql.SqlResult::empty())
            ErrorResponse(fields) =>
              if error is None {
                error = Some(error_from_fields(fields))
              }
            CopyInResponse(..) =>
              match self.refuse_copy_in() {
                Success(_) => ()
                other => return relay(other)
              }
            CopyOutResponse(..) | CopyData(_) | CopyDone =>
              if error is None {
                error = Some(
                  copy_error("COPY TO STDOUT needs PgConnection::copy_to"),
                )
              }
            ReadyForQuery(status~) => {
              self.tx_status = status
              return match error {
                Some(e) => Failure(e)
                None => Success(results)
              }
            }
            other => {
              self.broken = true
              self.socket.close()
              return Failure(
                protocol_error("unexpected message: \{@debug.to_string(other)}"),
              )
            }
          }
        other => return relay(other)
      }
    }
    Failure(closed_error())
  })
}
