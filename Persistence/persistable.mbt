/// - **Overlay**: higher-order — Schema-free Persistable descriptor and TTL-aware ResultPersistence over KeyValueStore.

///|
/// Schema-free descriptor describing how a request key `K` and its `@Concurrent.Exit[V, E]`
/// result are keyed, serialized, and deserialized for durable persistence.
pub struct Persistable[K, V, E] {
  priv primary_key_fn : (K) -> String
  priv encode_success : (V) -> String
  priv decode_success : (String) -> Result[V, String]
  priv encode_error : (E) -> String
  priv decode_error : (String) -> Result[E, String]
  priv exit_schema_opt : @Schema.Schema[@Concurrent.Exit[V, E]]?
}

///|
/// Construct a `Persistable[K, V, E]` descriptor from a primary-key extractor and
/// explicit string codecs for success values `V` and typed domain errors `E`.
#alias(new)
pub fn[K, V, E] Persistable::make(
  primary_key~ : (K) -> String,
  encode_success~ : (V) -> String,
  decode_success~ : (String) -> Result[V, String],
  encode_error~ : (E) -> String,
  decode_error~ : (String) -> Result[E, String],
) -> Persistable[K, V, E] {
  {
    primary_key_fn: primary_key,
    encode_success,
    decode_success,
    encode_error,
    decode_error,
    exit_schema_opt: None,
  }
}

///|
fn decode_cancel_reason_json(
  j : @json.Json,
) -> @Concurrent.CancelReason raise @Schema.SchemaError {
  match j {
    String(s) => @Concurrent.CancelReason::UserRequested(s)
    Object(obj) =>
      match persistable_json_string(obj, "_tag") {
        Some("UserRequested") =>
          @Concurrent.CancelReason::UserRequested(
            persistable_json_string(obj, "message").unwrap_or(""),
          )
        Some("SiblingFailed") =>
          @Concurrent.CancelReason::SiblingFailed(
            persistable_json_string(obj, "message").unwrap_or(""),
          )
        Some("TimedOut") => {
          let ms = match obj.get("duration_ms") {
            Some(String(s)) =>
              match parse_int64_view(s[:]) {
                Some(v) => v
                None =>
                  raise @Schema.SchemaError::SchemaError(
                    @Schema.Issue::InvalidValue(
                      actual=Some(j),
                      message="invalid TimedOut duration_ms",
                    ),
                  )
              }
            Some(Number(n, ..)) => n.to_int64()
            _ =>
              raise @Schema.SchemaError::SchemaError(
                @Schema.Issue::InvalidValue(
                  actual=Some(j),
                  message="missing TimedOut duration_ms",
                ),
              )
          }
          @Concurrent.CancelReason::TimedOut(ms)
        }
        Some("Superseded") =>
          @Concurrent.CancelReason::Superseded(
            persistable_json_string(obj, "message").unwrap_or(""),
          )
        Some("Shutdown") =>
          @Concurrent.CancelReason::Shutdown(
            persistable_json_string(obj, "message").unwrap_or(""),
          )
        _ =>
          raise @Schema.SchemaError::SchemaError(
            @Schema.Issue::InvalidValue(
              actual=Some(j),
              message="unknown CancelReason _tag",
            ),
          )
      }
    _ =>
      raise @Schema.SchemaError::SchemaError(
        @Schema.Issue::InvalidType(expected="CancelReason", actual=Some(j)),
      )
  }
}

///|
/// Effect's `Schema.Cause` JSON: the flat array of reasons. `Fail` carries the
/// encoded error; `Die` carries the defect (its message as a JSON string, or
/// `{"message","location"}` when a location is set, as our `Defect` is a
/// struct); `Interrupt` carries `"fiberId": null` (there are no fiber ids
/// here); a `Cleanup` failure, which Effect has no reason for, is written as a
/// `Die` whose defect is `{"name":"CleanupFailure",...}` and read back as one.
fn[E] encode_cause_json(
  cause : @Concurrent.Cause[E],
  failure : @Schema.Schema[E],
) -> @json.Json raise @Schema.SchemaError {
  let out : Array[@json.Json] = []
  for reason in cause.reasons {
    let obj : Map[String, @json.Json] = Map([])
    match reason {
      Fail(e) => {
        obj["_tag"] = @json.Json::string("Fail")
        obj["error"] = failure.encode(e)
      }
      Die(d) => {
        obj["_tag"] = @json.Json::string("Die")
        obj["defect"] = if d.location.is_empty() {
          @json.Json::string(d.message)
        } else {
          {
            "message": @json.Json::string(d.message),
            "location": @json.Json::string(d.location),
          }
        }
      }
      Interrupt(_) => {
        obj["_tag"] = @json.Json::string("Interrupt")
        obj["fiberId"] = @json.Json::null()
      }
      Cleanup(cf) => {
        obj["_tag"] = @json.Json::string("Die")
        obj["defect"] = {
          "name": @json.Json::string("CleanupFailure"),
          "resource": @json.Json::string(cf.resource),
          "message": @json.Json::string(cf.message),
          "timed_out": @json.Json::boolean(cf.timed_out),
        }
      }
    }
    out.push(@json.Json::object(obj))
  }
  @json.Json::array(out)
}

///|
fn[E] decode_cause_json(
  j : @json.Json,
  failure : @Schema.Schema[E],
) -> @Concurrent.Cause[E] raise @Schema.SchemaError {
  let obj = match j {
    Array(reasons) => {
      let mut cause = @Concurrent.Cause::empty()
      for r in reasons {
        cause = cause.combine(decode_cause_json(r, failure))
      }
      return cause
    }
    Object(m) => m
    _ =>
      raise @Schema.SchemaError::SchemaError(
        @Schema.Issue::InvalidType(expected="Cause", actual=Some(j)),
      )
  }
  match persistable_json_string(obj, "_tag") {
    Some("Empty") => @Concurrent.Cause::empty()
    Some("Fail") =>
      match obj.get("error") {
        Some(err_json) => @Concurrent.Cause::fail(failure.decode(err_json))
        None =>
          raise @Schema.SchemaError::SchemaError(
            @Schema.Issue::Pointer(
              path=[@Schema.PathSegment::Key("error")],
              issue=@Schema.Issue::MissingKey,
            ),
          )
      }
    Some("Die") =>
      match obj.get("defect") {
        Some(Object(dobj)) if persistable_json_string(dobj, "name") ==
          Some("CleanupFailure") =>
          @Concurrent.Cause::cleanup({
            resource: persistable_json_string(dobj, "resource").unwrap_or(""),
            message: persistable_json_string(dobj, "message").unwrap_or(""),
            timed_out: dobj.get("timed_out") is Some(True),
          })
        Some(Object(dobj)) => {
          let message = persistable_json_string(dobj, "message").unwrap_or("")
          let location = persistable_json_string(dobj, "location").unwrap_or("")
          @Concurrent.Cause::die({ message, location, })
        }
        Some(String(msg)) =>
          @Concurrent.Cause::die({ message: msg, location: "", })
        _ =>
          raise @Schema.SchemaError::SchemaError(
            @Schema.Issue::Pointer(
              path=[@Schema.PathSegment::Key("defect")],
              issue=@Schema.Issue::MissingKey,
            ),
          )
      }
    Some("Interrupt") =>
      match obj.get("reason") {
        Some(r_json) =>
          @Concurrent.Cause::interrupt(decode_cancel_reason_json(r_json))
        None =>
          @Concurrent.Cause::interrupt(UserRequested("interrupted (persisted)"))
      }
    Some("Cleanup") => {
      let resource = persistable_json_string(obj, "resource").unwrap_or("")
      let message = persistable_json_string(obj, "message").unwrap_or("")
      let timed_out = match obj.get("timed_out") {
        Some(True) => true
        _ => false
      }
      @Concurrent.Cause::cleanup({ resource, message, timed_out, })
    }
    Some("Sequential") | Some("Parallel") => {
      let left_json = match obj.get("left") {
        Some(lj) => lj
        None =>
          raise @Schema.SchemaError::SchemaError(
            @Schema.Issue::Pointer(
              path=[@Schema.PathSegment::Key("left")],
              issue=@Schema.Issue::MissingKey,
            ),
          )
      }
      let right_json = match obj.get("right") {
        Some(rj) => rj
        None =>
          raise @Schema.SchemaError::SchemaError(
            @Schema.Issue::Pointer(
              path=[@Schema.PathSegment::Key("right")],
              issue=@Schema.Issue::MissingKey,
            ),
          )
      }
      let left = decode_cause_json(left_json, failure)
      let right = decode_cause_json(right_json, failure)
      left.combine(right)
    }
    _ =>
      raise @Schema.SchemaError::SchemaError(
        @Schema.Issue::InvalidValue(
          actual=Some(j),
          message="unknown or missing Cause _tag",
        ),
      )
  }
}

///|
/// Construct a bidirectional JSON `@Schema.Schema[@Concurrent.Exit[V, E]]` encoding
/// `ExitSuccess(v)` as `{"_tag":"Success","value":...}` and `ExitFailure(cause)`
/// losslessly across `Fail`, `Die`, `Interrupt`, `Cleanup`, `Sequential`, `Parallel`,
/// and `Empty` causes (Effect `Persistable.exitSchema` parity).
pub fn[V, E] Persistable::exit_schema(
  success : @Schema.Schema[V],
  failure : @Schema.Schema[E],
) -> @Schema.Schema[@Concurrent.Exit[V, E]] {
  @Schema.Schema::declare_(
    expected="Exit",
    encode=exit => {
      let obj : Map[String, @json.Json] = Map([])
      match exit {
        ExitSuccess(v) => {
          obj["_tag"] = @json.Json::string("Success")
          obj["value"] = success.encode(v)
        }
        ExitFailure(cause) => {
          obj["_tag"] = @json.Json::string("Failure")
          obj["cause"] = encode_cause_json(cause, failure)
        }
      }
      @json.Json::object(obj)
    },
    decode=j => {
      let obj = match j {
        Object(m) => m
        _ =>
          raise @Schema.SchemaError::SchemaError(
            @Schema.Issue::InvalidType(expected="Exit", actual=Some(j)),
          )
      }
      match persistable_json_string(obj, "_tag") {
        Some("Success") =>
          match obj.get("value") {
            Some(v_json) =>
              @Concurrent.Exit::ExitSuccess(success.decode(v_json))
            None =>
              raise @Schema.SchemaError::SchemaError(
                @Schema.Issue::Pointer(
                  path=[@Schema.PathSegment::Key("value")],
                  issue=@Schema.Issue::MissingKey,
                ),
              )
          }
        Some("Failure") =>
          match obj.get("cause") {
            Some(c_json) =>
              @Concurrent.Exit::ExitFailure(decode_cause_json(c_json, failure))
            None =>
              raise @Schema.SchemaError::SchemaError(
                @Schema.Issue::Pointer(
                  path=[@Schema.PathSegment::Key("cause")],
                  issue=@Schema.Issue::MissingKey,
                ),
              )
          }
        _ =>
          raise @Schema.SchemaError::SchemaError(
            @Schema.Issue::InvalidValue(
              actual=Some(j),
              message="expected Exit _tag to be 'Success' or 'Failure'",
            ),
          )
      }
    },
  )
}

///|
/// Construct a `Persistable[K, V, E]` backed by `@Schema.Schema[V]` and `@Schema.Schema[E]`
/// using `Persistable::exit_schema` for lossless JSON persistence. Defaults `primary_key`
/// to `Show::to_string` when omitted.
pub fn[K : Show, V, E] Persistable::from_schema(
  success~ : @Schema.Schema[V],
  failure~ : @Schema.Schema[E],
  primary_key? : (K) -> String,
) -> Persistable[K, V, E] {
  let pk_fn = match primary_key {
    Some(f) => f
    None => k => k.to_string()
  }
  {
    primary_key_fn: pk_fn,
    encode_success: _ => "",
    decode_success: _ => Err("schema-backed Persistable"),
    encode_error: _ => "",
    decode_error: _ => Err("schema-backed Persistable"),
    exit_schema_opt: Some(Persistable::exit_schema(success, failure)),
  }
}

///|
/// Compute the stable persistence primary key for `key`.
pub fn[K, V, E] Persistable::primary_key(
  self : Persistable[K, V, E],
  key : K,
) -> String {
  (self.primary_key_fn)(key)
}

///|
/// Serialize an `@Concurrent.Exit[V, E]` into a deterministic JSON string using this
/// descriptor's success and error codecs.
pub fn[K, V, E] Persistable::serialize_exit(
  self : Persistable[K, V, E],
  exit : @Concurrent.Exit[V, E],
) -> Result[String, StoreError] {
  if self.exit_schema_opt is Some(schema) {
    return schema
      .encode_json_string_result(exit)
      .map_err(issue => StoreError::CodecError(issue.format()))
  }
  let obj : Map[String, @json.Json] = Map([])
  match exit {
    ExitSuccess(v) => {
      obj["tag"] = @json.Json::string("success")
      obj["value"] = @json.Json::string((self.encode_success)(v))
    }
    ExitFailure(cause) =>
      match cause.find_fail() {
        Some(e) => {
          obj["tag"] = @json.Json::string("failure")
          obj["error"] = @json.Json::string((self.encode_error)(e))
        }
        None =>
          match cause.find_die() {
            Some(d) => {
              obj["tag"] = @json.Json::string("defect")
              obj["message"] = @json.Json::string(d.message)
              obj["location"] = @json.Json::string(d.location)
            }
            None =>
              match cause.find_interrupt() {
                Some(reason) => {
                  obj["tag"] = @json.Json::string("interrupt")
                  obj["reason"] = @json.Json::string(reason.to_string())
                }
                None => obj["tag"] = @json.Json::string("empty")
              }
          }
      }
  }
  Ok(@json.Json::object(obj).stringify())
}

///|
fn persistable_json_string(
  obj : Map[String, @json.Json],
  field : String,
) -> String? {
  match obj.get(field) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
/// Deserialize a JSON string produced by `Persistable::serialize_exit` back into an
/// `@Concurrent.Exit[V, E]`.
pub fn[K, V, E] Persistable::deserialize_exit(
  self : Persistable[K, V, E],
  raw : String,
) -> Result[@Concurrent.Exit[V, E], StoreError] {
  if self.exit_schema_opt is Some(schema) {
    return schema
      .decode_json_string_result(raw)
      .map_err(issue => StoreError::CodecError(issue.format()))
  }
  let parsed = @json.parse(raw[:]) catch {
    err =>
      return Err(
        StoreError::CodecError(
          "Persistable::deserialize_exit invalid JSON: \{@debug.to_string(err)}",
        ),
      )
  }
  let obj = match parsed {
    Object(m) => m
    _ =>
      return Err(
        StoreError::CodecError(
          "Persistable::deserialize_exit expected JSON object",
        ),
      )
  }
  match persistable_json_string(obj, "tag") {
    Some("success") =>
      match persistable_json_string(obj, "value") {
        Some(encoded) =>
          match (self.decode_success)(encoded) {
            Ok(v) => Ok(@Concurrent.Exit::ExitSuccess(v))
            Err(msg) =>
              Err(
                StoreError::CodecError(
                  "Persistable::deserialize_exit success decode failed: \{msg}",
                ),
              )
          }
        None =>
          Err(
            StoreError::CodecError(
              "Persistable::deserialize_exit missing 'value' field",
            ),
          )
      }
    Some("failure") =>
      match persistable_json_string(obj, "error") {
        Some(encoded) =>
          match (self.decode_error)(encoded) {
            Ok(e) => Ok(@Concurrent.Exit::fail(e))
            Err(msg) =>
              Err(
                StoreError::CodecError(
                  "Persistable::deserialize_exit error decode failed: \{msg}",
                ),
              )
          }
        None =>
          Err(
            StoreError::CodecError(
              "Persistable::deserialize_exit missing 'error' field",
            ),
          )
      }
    Some("defect") => {
      let message = persistable_json_string(obj, "message").unwrap_or("defect")
      let location = persistable_json_string(obj, "location").unwrap_or(
        "Persistable::deserialize_exit",
      )
      Ok(@Concurrent.Exit::die({ message, location, }))
    }
    Some("interrupt") => {
      let reason = persistable_json_string(obj, "reason").unwrap_or(
        "interrupted",
      )
      Ok(@Concurrent.Exit::interrupt(UserRequested(reason)))
    }
    Some("empty") =>
      Ok(@Concurrent.Exit::ExitFailure(@Concurrent.Cause::empty()))
    _ =>
      Err(
        StoreError::CodecError(
          "Persistable::deserialize_exit unknown or missing 'tag' field",
        ),
      )
  }
}

///|
/// Durable exit-result persistence service backed by a `KeyValueStore` with
/// injectable `@Concurrent.Clock` support for deterministic TTL expiration.
pub struct ResultPersistence {
  priv store : KeyValueStore
  priv clock : @Concurrent.Clock?
}

///|
/// Typed, store-ID-namespaced exit store created from a `ResultPersistence`.
pub struct ResultPersistenceStore[K, V, E] {
  priv store : KeyValueStore
  priv persistable : Persistable[K, V, E]
  priv time_to_live : (@Concurrent.Exit[V, E], K) -> @Concurrent.Duration
  priv clock : @Concurrent.Clock?
}

///|
/// Construct a `ResultPersistence` backed by `store` and an optional deterministic `clock`.
#alias(from_kvs)
#alias(make)
pub fn ResultPersistence::from_kv(
  store : KeyValueStore,
  clock~ : @Concurrent.Clock? = None,
) -> ResultPersistence {
  { store, clock, }
}

///|
/// Construct an in-memory `ResultPersistence` backed by `KeyValueStore::memory()`.
pub fn ResultPersistence::memory(
  clock~ : @Concurrent.Clock? = None,
) -> ResultPersistence {
  { store: KeyValueStore::memory(), clock, }
}

///|
let result_persistence_service_tag : @Layer.ServiceTag[ResultPersistence] = @Layer.ServiceTag::new(
  "opraying/concurrent/Persistence/ResultPersistence",
)

///|
/// Return the canonical `@Layer.ServiceTag[ResultPersistence]` for layer injection.
pub fn ResultPersistence::tag() -> @Layer.ServiceTag[ResultPersistence] {
  result_persistence_service_tag
}

///|
/// Build a `@Layer.Layer[E]` providing an in-memory `ResultPersistence`.
pub fn[E] ResultPersistence::layer_memory(
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[ResultPersistence],
) -> @Layer.Layer[E] {
  let resolved = tag.unwrap_or(result_persistence_service_tag)
  @Layer.Layer::sync(resolved, () => ResultPersistence::memory(clock~))
}

///|
/// Build a `@Layer.Layer[E]` providing an in-memory backing `ResultPersistence`
/// (Effect `Persistence.layerBackingMemory` parity).
pub fn[E] ResultPersistence::layer_backing_memory(
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[ResultPersistence],
) -> @Layer.Layer[E] {
  ResultPersistence::layer_memory(clock~, tag?)
}

///|
/// Build a `@Layer.Layer[E]` providing a `ResultPersistence` backed by a given `KeyValueStore`.
pub fn[E] ResultPersistence::layer(
  store : KeyValueStore,
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[ResultPersistence],
) -> @Layer.Layer[E] {
  let resolved = tag.unwrap_or(result_persistence_service_tag)
  @Layer.Layer::succeed(resolved, ResultPersistence::from_kv(store, clock~))
}

///|
/// Build a `@Layer.Layer[E]` providing a `KeyValueStore`-backed `ResultPersistence`
/// (Effect `Persistence.layerBackingKvs` parity).
pub fn[E] ResultPersistence::layer_backing_kvs(
  kv : KeyValueStore,
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[ResultPersistence],
) -> @Layer.Layer[E] {
  ResultPersistence::layer(kv, clock~, tag?)
}

///|
/// Build a `@Layer.Layer[E]` providing `ResultPersistence` by resolving `KeyValueStore`
/// from the input `@Layer.Context`.
pub fn[E] ResultPersistence::layer_kvs(
  on_missing~ : (String) -> E,
  kv_tag? : @Layer.ServiceTag[KeyValueStore],
  clock~ : @Concurrent.Clock? = None,
  tag? : @Layer.ServiceTag[ResultPersistence],
) -> @Layer.Layer[E] {
  let resolved_kv = kv_tag.unwrap_or(kv_store_service_tag)
  let resolved = tag.unwrap_or(result_persistence_service_tag)
  @Layer.Layer::sync_outcome(resolved, ctx => {
    match ctx.require(resolved_kv) {
      Ok(kv) =>
        @Concurrent.Outcome::Success(ResultPersistence::from_kv(kv, clock~))
      Err(msg) => @Concurrent.Outcome::Failure(on_missing(msg))
    }
  })
}

///|
/// Convert an optional TTL `Duration` into an absolute expiration epoch millisecond
/// timestamp using `clock`. Returns `None` when `ttl` is `None` or `Infinity`.
#alias(unsafe_ttl_to_expires)
pub fn ResultPersistence::ttl_to_expires_ms(
  clock : @Concurrent.Clock,
  ttl : @Concurrent.Duration?,
) -> Int64? {
  match ttl {
    None => None
    Some(d) =>
      match duration_to_ms_opt(d) {
        None => None
        Some(ms) => Some(clock.now_ms() + ms)
      }
  }
}

///|
/// Create a namespaced `ResultPersistenceStore[K, V, E]` scoped under `store_id`
/// with per-exit `time_to_live` calculation (defaulting to infinite TTL).
pub fn[K, V, E] ResultPersistence::make_store(
  self : ResultPersistence,
  store_id~ : String,
  persistable~ : Persistable[K, V, E],
  time_to_live~ : (@Concurrent.Exit[V, E], K) -> @Concurrent.Duration = (
    _exit,
    _key,
  ) => @Concurrent.Duration::Infinity,
) -> ResultPersistenceStore[K, V, E] {
  let scoped = self.store.prefix_view(persistence_store_namespace(store_id))
  { store: scoped, persistable, time_to_live, clock: self.clock, }
}

///|
fn[K, V, E] ResultPersistenceStore::now_ms(
  self : ResultPersistenceStore[K, V, E],
) -> Int64 {
  match self.clock {
    Some(c) => c.now_ms()
    None => @async.now()
  }
}

///|
/// Effect's `storeNamespace`: the store id with `%` and `:` percent-encoded,
/// followed by `:`, so distinct store / key pairs never collide.
fn persistence_store_namespace(store_id : String) -> String {
  let sb = StringBuilder()
  for c in store_id {
    match c {
      '%' => sb.write_string("%25")
      ':' => sb.write_string("%3A")
      _ => sb.write_char(c)
    }
  }
  sb.write_char(':')
  sb.to_string()
}

///|
/// The stored form of Effect's `layerBackingKvs`: `JSON.stringify([encodedExit,
/// expiresAtMillis | null])`.
fn encode_persisted_result_envelope(
  expires_at_ms : Int64?,
  payload : String,
) -> String {
  let expires = match expires_at_ms {
    Some(ms) => ms.to_string()
    None => "null"
  }
  "[\{payload},\{expires}]"
}

///|
/// Parse a stored `[encodedExit, expires]` pair (Effect `layerBackingKvs`). A value
/// that is not a JSON array reads as absent, like Effect; `Err` means the text is
/// not JSON at all.
fn decode_persisted_result_envelope(
  raw : String,
) -> Result[(@json.Json, Int64?)?, String] {
  let parsed = @json.parse(raw[:]) catch {
    err => return Err(@debug.to_string(err))
  }
  match parsed {
    Array(items) => {
      let value = items.get(0).unwrap_or(@json.Json::null())
      let expires = match items.get(1) {
        Some(Number(n, ..)) => Some(n.to_int64())
        _ => None
      }
      Ok(Some((value, expires)))
    }
    _ => Ok(None)
  }
}

///|
/// Retrieve the persisted `@Concurrent.Exit[V, E]` for `key`, or `None` if absent
/// or expired. Expired entries are lazily removed from the underlying store.
pub async fn[K, V, E] ResultPersistenceStore::get(
  self : ResultPersistenceStore[K, V, E],
  key : K,
) -> @Concurrent.Outcome[@Concurrent.Exit[V, E]?, StoreError] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("ResultPersistenceStore::get cancelled"),
    )
  }
  let pk = self.persistable.primary_key(key)
  match self.store.get(pk) {
    Success(None) => @Concurrent.Outcome::Success(None)
    Success(Some(raw)) =>
      match decode_persisted_result_envelope(raw) {
        Err(msg) =>
          @Concurrent.Outcome::Failure(
            StoreError::CodecError(
              "Failed to parse value for key \{pk} from backing store: \{msg}",
            ),
          )
        Ok(None) | Ok(Some((Null, _))) => @Concurrent.Outcome::Success(None)
        Ok(Some((value, expires_at))) => {
          let payload = value.stringify()
          if expires_at is Some(exp) && exp <= self.now_ms() {
            ignore(
              @async.protect_from_cancel(() => self.store.remove(pk)) catch {
                _ => @Concurrent.Outcome::Success(false)
              },
            )
            @Concurrent.Outcome::Success(None)
          } else {
            match self.persistable.deserialize_exit(payload) {
              Ok(exit) => @Concurrent.Outcome::Success(Some(exit))
              Err(e) => @Concurrent.Outcome::Failure(e)
            }
          }
        }
      }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
    Defect(d) => Defect(d)
  }
}

///|
/// Retrieve persisted exits for all `keys` in input order.
pub async fn[K, V, E] ResultPersistenceStore::get_many(
  self : ResultPersistenceStore[K, V, E],
  keys : ArrayView[K],
) -> @Concurrent.Outcome[Array[@Concurrent.Exit[V, E]?], StoreError] noraise {
  let out : Array[@Concurrent.Exit[V, E]?] = Array(capacity=keys.length())
  for k in keys {
    match self.get(k) {
      Success(v) => out.push(v)
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  @Concurrent.Outcome::Success(out)
}

///|
/// Persist `exit` under `key` with optional explicit `ttl` (defaults to the store's
/// `time_to_live(exit, key)` function). Writes whose TTL is zero or negative are skipped.
pub async fn[K, V, E] ResultPersistenceStore::set(
  self : ResultPersistenceStore[K, V, E],
  key : K,
  exit : @Concurrent.Exit[V, E],
  ttl? : @Concurrent.Duration,
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("ResultPersistenceStore::set cancelled"),
    )
  }
  let effective_ttl = match ttl {
    Some(d) => d
    None => (self.time_to_live)(exit, key)
  }
  // Like Effect, a zero or negative TTL skips the write.
  let expires_at = match duration_to_ms_opt(effective_ttl) {
    None => None
    Some(ms) =>
      if ms <= 0L {
        return @Concurrent.Outcome::Success(())
      } else {
        Some(self.now_ms() + ms)
      }
  }
  let serialized = match self.persistable.serialize_exit(exit) {
    Ok(s) => s
    Err(e) => return @Concurrent.Outcome::Failure(e)
  }
  let pk = self.persistable.primary_key(key)
  self.store.set(pk, encode_persisted_result_envelope(expires_at, serialized))
}

///|
/// Persist multiple `(key, exit)` entries sequentially.
pub async fn[K, V, E] ResultPersistenceStore::set_many(
  self : ResultPersistenceStore[K, V, E],
  entries : ArrayView[(K, @Concurrent.Exit[V, E])],
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  for pair in entries {
    let (k, ex) = pair
    match self.set(k, ex) {
      Success(_) => ()
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, cfs) => return FailureWithCleanup(e, cfs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cfs) => return InterruptedWithCleanup(r, cfs)
      Defect(d) => return Defect(d)
    }
  }
  @Concurrent.Outcome::Success(())
}

///|
/// Remove the persisted exit for `key`, returning `true` if an entry existed.
pub async fn[K, V, E] ResultPersistenceStore::remove(
  self : ResultPersistenceStore[K, V, E],
  key : K,
) -> @Concurrent.Outcome[Bool, StoreError] noraise {
  let pk = self.persistable.primary_key(key)
  self.store.remove(pk)
}

///|
/// Clear all persisted exits belonging to this store's `store_id` namespace.
pub async fn[K, V, E] ResultPersistenceStore::clear(
  self : ResultPersistenceStore[K, V, E],
) -> @Concurrent.Outcome[Unit, StoreError] noraise {
  self.store.clear()
}

///|
/// Look up the persisted exit for `key`; on a miss or expiration, run `compute(key)`,
/// persist the resulting exit according to this store's TTL policy, and return it.
pub async fn[K, V, E] ResultPersistenceStore::get_or_compute(
  self : ResultPersistenceStore[K, V, E],
  key : K,
  compute : async (K) -> @Concurrent.Exit[V, E],
) -> @Concurrent.Outcome[@Concurrent.Exit[V, E], StoreError] noraise {
  match self.get(key) {
    Success(Some(hit)) => @Concurrent.Outcome::Success(hit)
    Success(None) => {
      let computed : @Concurrent.Exit[V, E] = match
        (@async.handle_cancellation(() => compute(key)) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: "ResultPersistenceStore::get_or_compute raised: \{@debug.to_string(err)}",
                location: "ResultPersistenceStore::get_or_compute",
              }),
            )
        }) {
        Some(ex) => ex
        None =>
          return @Concurrent.Outcome::Interrupted(
            UserRequested("ResultPersistenceStore::get_or_compute cancelled"),
          )
      }
      match self.set(key, computed) {
        Success(_) => @Concurrent.Outcome::Success(computed)
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
        Defect(d) => Defect(d)
      }
    }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, cfs) => FailureWithCleanup(e, cfs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cfs) => InterruptedWithCleanup(r, cfs)
    Defect(d) => Defect(d)
  }
}
