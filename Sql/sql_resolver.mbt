/// - **Overlay**: higher-order — Effect-v4 `SqlResolver`: batched, Schema-typed SQL request resolvers (ordered, grouped, find_by_id, void) on the Resilience `RequestResolver`.

///|
/// Resolves `payload` through `resolver`, batching it with concurrent requests (Effect
/// `SqlResolver.request`).
pub async fn[K : Eq + Hash, V] request(
  payload : K,
  resolver : @Resilience.RequestResolver[K, V, SqlSchemaError],
) -> @Concurrent.Outcome[V, SqlSchemaError] noraise {
  @Resilience.request(payload, resolver)
}

///|
/// Encodes each entry's payload; entries that fail to encode are completed with the
/// error. Returns (encoded payloads, their entries).
fn[K, V] partition_requests(
  entries : ArrayView[@Resilience.RequestEntry[K, V, SqlSchemaError]],
  schema : @Schema.Schema[K],
) -> (Array[Json], Array[@Resilience.RequestEntry[K, V, SqlSchemaError]]) {
  let inputs : Array[Json] = []
  let kept : Array[@Resilience.RequestEntry[K, V, SqlSchemaError]] = []
  for entry in entries {
    match encode_request(schema, entry.key()) {
      Ok(j) => {
        inputs.push(j)
        kept.push(entry)
      }
      Err(e) => ignore(entry.fail(e))
    }
  }
  (inputs, kept)
}

///|
fn[K, V, A] fail_all(
  entries : ArrayView[@Resilience.RequestEntry[K, V, SqlSchemaError]],
  outcome : @Concurrent.Outcome[A, SqlError],
) -> Unit {
  let exit : @Concurrent.Exit[V, SqlSchemaError] = @Concurrent.Exit::from_outcome(
    relay(outcome).map_error(e => Sql(e)),
  )
  for entry in entries {
    ignore(entry.complete(exit))
  }
}

///|
fn[K, V] fail_all_with(
  entries : ArrayView[@Resilience.RequestEntry[K, V, SqlSchemaError]],
  error : SqlSchemaError,
) -> Unit {
  for entry in entries {
    ignore(entry.fail(error))
  }
}

///|
/// A resolver whose `execute` returns exactly one row per request, in request order
/// (Effect `SqlResolver.ordered`); a different row count fails the batch with
/// `ResultLengthMismatch`.
pub fn[Req : Eq + Hash, A] ordered(
  request~ : @Schema.Schema[Req],
  result~ : @Schema.Schema[A],
  execute~ : async (Array[Json]) -> @Concurrent.Outcome[Array[Row], SqlError] noraise,
  batch_window_ms~ : Int32 = 0,
  max_batch_size~ : Int32 = 1024,
) -> @Resilience.RequestResolver[Req, A, SqlSchemaError] {
  @Resilience.RequestResolver::make_batched(
    entries => {
      let (inputs, kept) = partition_requests(entries, request)
      if inputs.length() == 0 {
        return
      }
      match guarded("SqlResolver.ordered", () => execute(inputs)) {
        Success(rows) => {
          if rows.length() != inputs.length() {
            fail_all_with(
              kept,
              ResultLengthMismatch(
                expected=inputs.length(),
                actual=rows.length(),
              ),
            )
            return
          }
          match decode_rows(result, rows) {
            Ok(values) =>
              for i, entry in kept {
                ignore(entry.succeed(values[i]))
              }
            Err(e) => fail_all_with(kept, e)
          }
        }
        other => fail_all(kept, other)
      }
    },
    batch_window_ms~,
    max_batch_size~,
  )
}

///|
/// A resolver that groups rows by key (Effect `SqlResolver.grouped`): each request
/// receives the decoded rows whose `result_group_key` equals its
/// `request_group_key`, or `NoSuchElement` when there are none.
pub fn[Req : Eq + Hash, K : Eq + Hash, A] grouped(
  request~ : @Schema.Schema[Req],
  request_group_key~ : (Req) -> K,
  result~ : @Schema.Schema[A],
  result_group_key~ : (A, Row) -> K,
  execute~ : async (Array[Json]) -> @Concurrent.Outcome[Array[Row], SqlError] noraise,
  batch_window_ms~ : Int32 = 0,
  max_batch_size~ : Int32 = 1024,
) -> @Resilience.RequestResolver[Req, Array[A], SqlSchemaError] {
  @Resilience.RequestResolver::make_batched(
    entries => {
      let (inputs, kept) = partition_requests(entries, request)
      if inputs.length() == 0 {
        return
      }
      match guarded("SqlResolver.grouped", () => execute(inputs)) {
        Success(rows) =>
          match decode_rows(result, rows) {
            Ok(values) => {
              let groups : Map[K, Array[A]] = Map([])
              for i, v in values {
                let k = result_group_key(v, rows[i])
                match groups.get(k) {
                  Some(arr) => arr.push(v)
                  None => groups[k] = [v]
                }
              }
              for entry in kept {
                match groups.get(request_group_key(entry.key())) {
                  Some(arr) => ignore(entry.succeed(arr))
                  None => ignore(entry.fail(NoSuchElement))
                }
              }
            }
            Err(e) => fail_all_with(kept, e)
          }
        other => fail_all(kept, other)
      }
    },
    batch_window_ms~,
    max_batch_size~,
  )
}

///|
/// A resolver keyed by id (Effect `SqlResolver.findById`): `execute` receives the
/// encoded ids once each, and every request gets the row whose `result_id` matches
/// its id, or `NoSuchElement`.
pub fn[Id : Eq + Hash, A] find_by_id(
  id~ : @Schema.Schema[Id],
  result~ : @Schema.Schema[A],
  result_id~ : (A, Row) -> Id,
  execute~ : async (Array[Json]) -> @Concurrent.Outcome[Array[Row], SqlError] noraise,
  batch_window_ms~ : Int32 = 0,
  max_batch_size~ : Int32 = 1024,
) -> @Resilience.RequestResolver[Id, A, SqlSchemaError] {
  @Resilience.RequestResolver::make_batched(
    entries => {
      // One input per distinct id; every entry with that id shares the answer.
      let by_id : Map[
        Id,
        Array[@Resilience.RequestEntry[Id, A, SqlSchemaError]],
      ] = Map([])
      let order : Array[Id] = []
      for entry in entries {
        match by_id.get(entry.key()) {
          Some(arr) => arr.push(entry)
          None => {
            by_id[entry.key()] = [entry]
            order.push(entry.key())
          }
        }
      }
      let inputs : Array[Json] = []
      let pending : Array[@Resilience.RequestEntry[Id, A, SqlSchemaError]] = []
      for key in order {
        let group = by_id.get(key).unwrap_or([])
        match encode_request(id, key) {
          Ok(j) => {
            inputs.push(j)
            pending.push_iter(group.iter())
          }
          Err(e) => {
            fail_all_with(group, e)
            by_id.remove(key)
          }
        }
      }
      if inputs.length() == 0 {
        return
      }
      match guarded("SqlResolver.findById", () => execute(inputs)) {
        Success(rows) =>
          match decode_rows(result, rows) {
            Ok(values) => {
              for i, v in values {
                let key = result_id(v, rows[i])
                match by_id.get(key) {
                  Some(group) => {
                    for entry in group {
                      ignore(entry.succeed(v))
                    }
                    by_id.remove(key)
                  }
                  None => ()
                }
              }
              for _, group in by_id {
                fail_all_with(group, NoSuchElement)
              }
            }
            Err(e) => fail_all_with(pending, e)
          }
        other => fail_all(pending, other)
      }
    },
    batch_window_ms~,
    max_batch_size~,
  )
}

///|
/// A resolver for writes without results (Effect `SqlResolver.void`).
pub fn[Req : Eq + Hash, X] void_resolver(
  request~ : @Schema.Schema[Req],
  execute~ : async (Array[Json]) -> @Concurrent.Outcome[X, SqlError] noraise,
  batch_window_ms~ : Int32 = 0,
  max_batch_size~ : Int32 = 1024,
) -> @Resilience.RequestResolver[Req, Unit, SqlSchemaError] {
  @Resilience.RequestResolver::make_batched(
    entries => {
      let (inputs, kept) = partition_requests(entries, request)
      if inputs.length() == 0 {
        return
      }
      match guarded("SqlResolver.void", () => execute(inputs)) {
        Success(_) =>
          for entry in kept {
            ignore(entry.succeed(()))
          }
        other => fail_all(kept, other)
      }
    },
    batch_window_ms~,
    max_batch_size~,
  )
}
