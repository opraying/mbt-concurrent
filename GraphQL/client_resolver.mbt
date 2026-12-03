/// - **Overlay**: higher-order — Batched data loading over GraphQL (Effect `GraphQLResolver`): `RequestResolver`s that answer many keys with one list query (`ordered`, `find_by_id`) or one aliased document (`aliased`).

///|
fn canonical_json(value : Json) -> String {
  fn sort(j : Json) -> Json {
    match j {
      Object(m) => {
        let keys = m.keys().collect()
        keys.sort()
        let out : Map[String, Json] = Map([])
        for k in keys {
          out[k] = sort(m.get(k).unwrap_or(Json::null()))
        }
        Json::object(out)
      }
      Array(items) => Json::array(items.map(sort))
      other => other
    }
  }
  sort(value).stringify()
}

///|
fn entry_index(
  error : GraphQLError,
  path : ArrayView[String],
  length : Int32,
) -> Int32? {
  guard error.path is Some(p) && p.length() > path.length() else { return None }
  for i, seg in path {
    guard p[i] is Key(k) && k == seg else { return None }
  }
  match p[path.length()] {
    Index(i) if i >= 0 && i < length => Some(i)
    _ => None
  }
}

///|
/// The list at `path` and whether its parent reports more pages.
fn find_list(data : Json, path : ArrayView[String]) -> (Array[Json], Bool)? {
  let mut parent = data
  for i in 0..<(path.length() - 1) {
    parent = match parent {
      Object(m) => m.get(path[i]).unwrap_or(Json::null())
      _ => Json::null()
    }
  }
  guard parent is Object(m) else { return None }
  guard m.get(path[path.length() - 1]) is Some(Array(items)) else {
    return None
  }
  let truncated = match m.get("pageInfo") {
    Some(Object(info)) => info.get("hasNextPage") is Some(True)
    _ => false
  }
  Some((items, truncated))
}

///|
fn matches_typename(item : Json, typename : String?) -> Bool {
  match item {
    Null => false
    Object(m) =>
      match typename {
        None => true
        Some(t) => m.get("__typename") is Some(String(n)) && n == t
      }
    _ => typename is None
  }
}

///|
fn truncated_error(path : ArrayView[String]) -> GraphQLClientErrorReason {
  DecodeError(
    "pageInfo.hasNextPage is true next to \{path.iter().collect().join(".")}, so results beyond the page would be reported missing. Make the page size at least the RequestResolver batch size",
  )
}

///|
/// Group entries by key, keeping first-seen key order.
fn[K : Eq + Hash, V, E] dedupe(
  entries : ArrayView[@Resilience.RequestEntry[K, V, E]],
) -> (Array[K], Map[K, Array[@Resilience.RequestEntry[K, V, E]]]) {
  let keys = []
  let by_key : Map[K, Array[@Resilience.RequestEntry[K, V, E]]] = Map([])
  for entry in entries {
    let key = entry.key()
    match by_key.get(key) {
      Some(list) => list.push(entry)
      None => {
        keys.push(key)
        by_key[key] = [entry]
      }
    }
  }
  (keys, by_key)
}

///|
fn[K, V, E] fail_all(
  entries : ArrayView[@Resilience.RequestEntry[K, V, E]],
  e : E,
) -> Unit {
  for entry in entries {
    entry.fail(e) |> ignore
  }
}

///|
/// Run a batch query with partial-result semantics: the response, or the
/// error every entry fails with.
async fn[V, R] GraphQLClient::batch_result(
  self : GraphQLClient,
  op : Operation[V, R],
  variables : V,
) -> (ExecutionResult, Json) {
  let result = self.execute_result(op, variables, headers=[], url_params=[])
  let partial = op.decode_partial(result, self.clock.now_ms())
  (partial.result, result.data.unwrap_or(Json::null()))
}

///|
/// A resolver that loads many keys with one query returning a list in key
/// order (Effect `GraphQLResolver.ordered`). `variables(keys)` builds the
/// variables, `path` locates the list in `data`, `item` decodes its
/// entries. An entry that is null, or whose `__typename` differs from
/// `typename`, resolves to `None`; GraphQL errors under `path.<index>`
/// fail only that key.
pub fn[V, R, K : Eq + Hash, I] GraphQLClient::ordered_resolver(
  self : GraphQLClient,
  op : Operation[V, R],
  variables~ : (ArrayView[K]) -> V,
  path~ : ArrayView[String],
  item~ : @Schema.Schema[I],
  typename? : String,
  batch_window_ms~ : Int32 = 0,
  max_batch_size~ : Int32 = 1024,
) -> @Resilience.RequestResolver[K, I?, GraphQLClientError] {
  let path = path.to_owned()
  let fail_with = (reason : GraphQLClientErrorReason) => {
    client_error(op.name, reason)
  }
  @Resilience.RequestResolver::make_batched(
    entries => {
      let (keys, by_key) = dedupe(entries)
      let (result, data) = self.batch_result(op, variables(keys)) catch {
        GraphQLClientError(..) as e => {
          fail_all(entries, e)
          return
        }
        err => {
          fail_all(
            entries,
            client_error(op.name, EncodeError(error_message(err))),
          )
          return
        }
      }
      let by_index : Map[Int32, Array[GraphQLError]] = Map([])
      for error in result.errors {
        guard entry_index(error, path, keys.length()) is Some(i) else {
          fail_all(entries, fail_response(op.name, result, self.clock.now_ms()))
          return
        }
        match by_index.get(i) {
          Some(list) => list.push(error)
          None => by_index[i] = [error]
        }
      }
      guard find_list(data, path) is Some((items, truncated)) else {
        if result.errors.length() > 0 {
          fail_all(entries, fail_response(op.name, result, self.clock.now_ms()))
        } else {
          for entry in entries {
            entry.succeed(None) |> ignore
          }
        }
        return
      }
      if truncated {
        fail_all(entries, fail_with(truncated_error(path)))
        return
      }
      if items.length() != keys.length() {
        fail_all(
          entries,
          fail_with(
            DecodeError(
              "Expected \{keys.length()} entries at \{path.join(".")}, received \{items.length()}",
            ),
          ),
        )
        return
      }
      for i, key in keys {
        let targets = by_key.get(key).unwrap_or([])
        match by_index.get(i) {
          Some(errors) => {
            let reason = ResponseError(
              ResponseError::of_result(
                { ..result, data: None, extensions: None, },
                errors~,
                now_ms=self.clock.now_ms(),
              ),
            )
            fail_all(targets, fail_with(reason))
          }
          None =>
            if matches_typename(items[i], typename) {
              match (Ok(item.decode(items[i])) catch { err => Err(err) }) {
                Ok(v) =>
                  for t in targets {
                    t.succeed(Some(v)) |> ignore
                  }
                Err(err) =>
                  fail_all(targets, fail_with(DecodeError(schema_message(err))))
              }
            } else {
              for t in targets {
                t.succeed(None) |> ignore
              }
            }
        }
      }
    },
    batch_window_ms~,
    max_batch_size~,
  )
}

///|
/// A resolver that loads many keys with one query returning a list in any
/// order, matched back by `key(item)` (Effect `GraphQLResolver.findById`).
/// Keys without a matching item resolve to `None`; any GraphQL error fails
/// the batch.
pub fn[V, R, K : Eq + Hash, I] GraphQLClient::find_by_id_resolver(
  self : GraphQLClient,
  op : Operation[V, R],
  variables~ : (ArrayView[K]) -> V,
  path~ : ArrayView[String],
  item~ : @Schema.Schema[I],
  key~ : (I) -> K,
  typename? : String,
  batch_window_ms~ : Int32 = 0,
  max_batch_size~ : Int32 = 1024,
) -> @Resilience.RequestResolver[K, I?, GraphQLClientError] {
  let path = path.to_owned()
  @Resilience.RequestResolver::make_batched(
    entries => {
      let (keys, by_key) = dedupe(entries)
      let (result, data) = self.batch_result(op, variables(keys)) catch {
        GraphQLClientError(..) as e => {
          fail_all(entries, e)
          return
        }
        err => {
          fail_all(
            entries,
            client_error(op.name, EncodeError(error_message(err))),
          )
          return
        }
      }
      if result.errors.length() > 0 {
        fail_all(entries, fail_response(op.name, result, self.clock.now_ms()))
        return
      }
      guard find_list(data, path) is Some((items, truncated)) else {
        for entry in entries {
          entry.succeed(None) |> ignore
        }
        return
      }
      if truncated {
        fail_all(entries, client_error(op.name, truncated_error(path)))
        return
      }
      for raw in items {
        if !matches_typename(raw, typename) {
          continue
        }
        let v = item.decode(raw) catch {
          err => {
            fail_all(
              entries,
              client_error(op.name, DecodeError(schema_message(err))),
            )
            return
          }
        }
        let k = key(v)
        match by_key.get(k) {
          Some(targets) => {
            by_key.remove(k)
            for t in targets {
              t.succeed(Some(v)) |> ignore
            }
          }
          None => ()
        }
      }
      for _, targets in by_key {
        for t in targets {
          t.succeed(None) |> ignore
        }
      }
    },
    batch_window_ms~,
    max_batch_size~,
  )
}

///|
/// A resolver that runs a templated operation for many variable sets as one
/// aliased document (Effect `GraphQLResolver.aliased`): up to
/// `max_batch_size` (default 10) distinct variable sets are rendered with
/// `DocumentTemplate::render_slices`, sent with POST, and split back.
/// Fails when the operation has no template or the template cannot be
/// sliced.
pub fn[V : Eq + Hash, R] GraphQLClient::aliased_resolver(
  self : GraphQLClient,
  op : Operation[V, R],
  batch_window_ms~ : Int32 = 0,
  max_batch_size~ : Int32 = 10,
) -> @Resilience.RequestResolver[V, R, GraphQLClientError] raise Failure {
  guard op.template is Some(template) else {
    raise Failure(
      "GraphQLResolver.aliased: operation \{op.name} has no document template",
    )
  }
  if template.unsliceable_reason() is Some(reason) {
    raise Failure(
      "GraphQLResolver.aliased: cannot batch operation \{op.name}: \{reason}",
    )
  }
  @Resilience.RequestResolver::make_batched(
    entries => {
      let slices : Array[
        (Json, Array[@Resilience.RequestEntry[V, R, GraphQLClientError]]),
      ] = []
      let by_json : Map[String, Int32] = Map([])
      for entry in entries {
        let encoded = op.variables.encode(entry.key()) catch {
          err => {
            entry.fail(client_error(op.name, EncodeError(schema_message(err))))
            |> ignore
            continue
          }
        }
        let json = canonical_json(encoded)
        match by_json.get(json) {
          Some(i) => slices[i].1.push(entry)
          None => {
            by_json[json] = slices.length()
            slices.push((encoded, [entry]))
          }
        }
      }
      if slices.length() == 0 {
        return
      }
      let complete = (
        targets : Array[@Resilience.RequestEntry[V, R, GraphQLClientError]],
        outcome : Result[R, GraphQLClientError],
      ) => {
        for t in targets {
          match outcome {
            Ok(v) => t.succeed(v) |> ignore
            Err(e) => t.fail(e) |> ignore
          }
        }
      }
      if self.backend is Test(_) {
        for slice in slices {
          let outcome = match self.execute(op, slice.1[0].key()) {
            Success(v) => Ok(v)
            Failure(e) => Err(e)
            other =>
              Err(
                client_error(
                  op.name,
                  TransportError(
                    TransportError::make(
                      "The request did not complete: \{@debug.to_string(other.cancel_reason())}",
                    ),
                  ),
                ),
              )
          }
          complete(slice.1, outcome)
        }
        return
      }
      let prefixes = Array::makei(slices.length(), i => "_\{i}_")
      let query = template.render_slices(op.kind, op.name, prefixes)
      let variables : Map[String, Json] = Map([])
      for i, slice in slices {
        if slice.0 is Object(m) {
          for k, v in m {
            variables[prefixes[i] + k] = v
          }
        }
      }
      let request = GraphQLRequest::make(
        op.kind,
        query,
        op.name,
        variables=Json::object(variables),
        force_post=true,
      )
      let result = self.run_request(op.erase(), request) catch {
        GraphQLClientError(..) as e => {
          for slice in slices {
            complete(slice.1, Err(e))
          }
          return
        }
        err => raise err
      }
      match template.split_result(result, prefixes) {
        None => {
          let e = fail_response(op.name, result, self.clock.now_ms())
          for slice in slices {
            complete(slice.1, Err(e))
          }
        }
        Some(results) =>
          for i, slice in slices {
            let outcome = Ok(op.decode_strict(results[i], self.clock.now_ms())) catch {
              e => Err(e)
            }
            complete(slice.1, outcome)
          }
      }
    },
    batch_window_ms~,
    max_batch_size~,
  )
}

///|
/// Request `key` from `resolver` (Effect `GraphQLResolver.request`):
/// concurrent requests in the same batch window share one GraphQL call.
pub async fn[K : Eq + Hash, V] resolver_request(
  key : K,
  resolver : @Resilience.RequestResolver[K, V, GraphQLClientError],
) -> @Concurrent.Outcome[V, GraphQLClientError] noraise {
  @Resilience.request(key, resolver)
}
