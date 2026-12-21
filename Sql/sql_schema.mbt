/// - **Overlay**: higher-order — Effect-v4 `SqlSchema`: Schema-encoded requests and Schema-decoded results around SQL execution (find_all / find_non_empty / find_one / find_one_option / void).

///|
/// Failure of a Schema-typed SQL operation: the SQL itself, request encoding or row
/// decoding, a missing row (Effect `NoSuchElementError`), or a resolver batch that
/// returned the wrong number of rows (Effect `ResultLengthMismatch`).
#derive(Eq, @debug.Debug)
pub(all) enum SqlSchemaError {
  Sql(SqlError)
  Schema(@Schema.SchemaError)
  NoSuchElement
  ResultLengthMismatch(expected~ : Int32, actual~ : Int32)
}

///|
/// Human-readable message (Effect wording for `ResultLengthMismatch`).
pub fn SqlSchemaError::message(self : SqlSchemaError) -> String {
  match self {
    Sql(e) => e.message()
    Schema(e) => e.issue().format(report_input=false)
    NoSuchElement => "NoSuchElementError"
    ResultLengthMismatch(expected~, actual~) =>
      "Expected \{expected} results but got \{actual}"
  }
}

///|
pub impl Show for SqlSchemaError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
pub extend SqlSchemaError with Show::{output, to_string}

///|
fn[Req] encode_request(
  schema : @Schema.Schema[Req],
  request : Req,
) -> Result[Json, SqlSchemaError] {
  try schema.encode(request) catch {
    e => Err(Schema(e))
  } noraise {
    j => Ok(j)
  }
}

///|
fn[A] decode_row(
  schema : @Schema.Schema[A],
  row : Row,
) -> Result[A, SqlSchemaError] {
  try schema.decode(row.to_json()) catch {
    e => Err(Schema(e))
  } noraise {
    a => Ok(a)
  }
}

///|
fn[A] decode_rows(
  schema : @Schema.Schema[A],
  rows : ArrayView[Row],
) -> Result[Array[A], SqlSchemaError] {
  // Decode the rows as one array (Effect `Schema.Array(Result)`), so row
  // failures keep their `[i]` path; only the first failure is reported
  // (Effect's `decodeUnknownEffect` default, `errors: "first"`).
  let json = Json::array(rows.iter().map(row => row.to_json()).collect())
  try @Schema.Schema::array(schema).decode(json, errors=First) catch {
    e => Err(Schema(e))
  } noraise {
    xs => Ok(xs)
  }
}

///|
/// Encodes the request, runs `execute` with the encoded JSON, and decodes every row
/// (Effect `SqlSchema.findAll`).
pub fn[Req, A] find_all(
  request~ : @Schema.Schema[Req],
  result~ : @Schema.Schema[A],
  execute~ : async (Json) -> @Concurrent.Outcome[Array[Row], SqlError] noraise,
) -> async (Req) -> @Concurrent.Outcome[Array[A], SqlSchemaError] noraise {
  req => {
    let encoded = match encode_request(request, req) {
      Ok(j) => j
      Err(e) => return Failure(e)
    }
    match guarded("SqlSchema.findAll", () => execute(encoded)) {
      Success(rows) =>
        match decode_rows(result, rows) {
          Ok(xs) => Success(xs)
          Err(e) => Failure(e)
        }
      other => relay(other).map_error(e => Sql(e))
    }
  }
}

///|
/// `find_all` that fails with `NoSuchElement` on no rows (Effect `SqlSchema.findNonEmpty`).
pub fn[Req, A] find_non_empty(
  request~ : @Schema.Schema[Req],
  result~ : @Schema.Schema[A],
  execute~ : async (Json) -> @Concurrent.Outcome[Array[Row], SqlError] noraise,
) -> async (Req) -> @Concurrent.Outcome[Array[A], SqlSchemaError] noraise {
  let find = find_all(request~, result~, execute~)
  req => {
    match find(req) {
      Success(xs) if xs.length() == 0 => Failure(NoSuchElement)
      other => other
    }
  }
}

///|
/// Decodes the first row, failing with `NoSuchElement` on no rows (Effect
/// `SqlSchema.findOne`).
pub fn[Req, A] find_one(
  request~ : @Schema.Schema[Req],
  result~ : @Schema.Schema[A],
  execute~ : async (Json) -> @Concurrent.Outcome[Array[Row], SqlError] noraise,
) -> async (Req) -> @Concurrent.Outcome[A, SqlSchemaError] noraise {
  let find = find_one_option(request~, result~, execute~)
  req => {
    match find(req) {
      Success(Some(a)) => Success(a)
      Success(None) => Failure(NoSuchElement)
      other => relay(other)
    }
  }
}

///|
/// Decodes the first row, or `None` on no rows (Effect `SqlSchema.findOneOption`).
pub fn[Req, A] find_one_option(
  request~ : @Schema.Schema[Req],
  result~ : @Schema.Schema[A],
  execute~ : async (Json) -> @Concurrent.Outcome[Array[Row], SqlError] noraise,
) -> async (Req) -> @Concurrent.Outcome[A?, SqlSchemaError] noraise {
  req => {
    let encoded = match encode_request(request, req) {
      Ok(j) => j
      Err(e) => return Failure(e)
    }
    match guarded("SqlSchema.findOne", () => execute(encoded)) {
      Success(rows) =>
        if rows.length() == 0 {
          Success(None)
        } else {
          match decode_row(result, rows[0]) {
            Ok(a) => Success(Some(a))
            Err(e) => Failure(e)
          }
        }
      other => relay(other).map_error(e => Sql(e))
    }
  }
}

///|
/// Encodes the request and runs `execute`, discarding its result (Effect
/// `SqlSchema.void`).
pub fn[Req, X] void_(
  request~ : @Schema.Schema[Req],
  execute~ : async (Json) -> @Concurrent.Outcome[X, SqlError] noraise,
) -> async (Req) -> @Concurrent.Outcome[Unit, SqlSchemaError] noraise {
  req => {
    let encoded = match encode_request(request, req) {
      Ok(j) => j
      Err(e) => return Failure(e)
    }
    guarded("SqlSchema.void", () => execute(encoded))
    .map(_ => ())
    .map_error(e => Sql(e))
  }
}
