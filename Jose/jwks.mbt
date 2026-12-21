/// - **Overlay**: builder-values — Effect-v4 `Jwks`: public JSON Web Key Sets, key selection by `alg` / `kid` / `use`, and the `Jwks` service over a local set or a cached remote set fetched with the Http client.

///|
/// The algorithm, and optionally the key id, of the key to resolve (Effect
/// `Jwks.Selection`). `protected_header` is the unauthenticated header when
/// resolving a token's key: use it only for key selection.
pub struct JwkSelection {
  algorithm : JwsAlgorithm
  kid : String?
  protected_header : JwsProtectedHeader?
}

///|
/// Build a selection.
pub fn JwkSelection::make(
  algorithm : JwsAlgorithm,
  kid? : String,
  protected_header? : JwsProtectedHeader,
) -> JwkSelection {
  { algorithm, kid, protected_header, }
}

///|
/// A set of public JWKs (Effect `Jwks.KeySet`, RFC 7517 section 5).
///
/// Keys of other families or curves are kept but never selected. Private or
/// symmetric members anywhere in the set are rejected: a key set is public.
pub struct KeySet {
  priv keys : Array[Jwk]
}

///|
fn key_set_of(keys : ArrayView[Jwk]) -> KeySet raise JoseError {
  for key in keys {
    if key.is_private() {
      invalid_key("A key set cannot contain private or symmetric keys")
    }
  }
  { keys: keys.to_owned(), }
}

///|
/// A key set from JWKs. Fails with `InvalidKey` when any key is private or
/// symmetric.
pub fn KeySet::make(
  keys : ArrayView[Jwk],
) -> @Concurrent.Outcome[KeySet, JoseError] {
  run_jose(() => key_set_of(keys))
}

///|
fn key_set_from_json(json : Json) -> KeySet raise JoseError {
  guard json is Object(document) && document.get("keys") is Some(Array(items)) else {
    invalid_key("A key set must be an object with a keys array")
  }
  key_set_of(items.map(item => key_set_jwk_from_json(item)))
}

///|
/// Reads one member of a key set the way Effect's KeySet schema does.
/// RSA keys and EC / OKP keys on a registered curve follow the public JWK
/// rules, except that key_ops may repeat an operation and a key member may be
/// the empty string. Keys of other families or curves only need a string kty
/// and, when present, a string crv; they are kept but never selected. Private
/// or symmetric members are rejected everywhere.
fn key_set_jwk_from_json(json : Json) -> Jwk raise JoseError {
  guard json is Object(members) && members.get("kty") is Some(String(kty)) else {
    invalid_key("Expected a JWK with a string kty member")
  }
  if members.get("crv") is Some(crv) && !(crv is String(_)) {
    invalid_key("The JWK crv member must be a string")
  }
  let supported = match (kty, members.get("crv")) {
    ("RSA", _) => true
    ("EC", Some(String("P-256" | "P-384" | "P-521"))) => true
    ("OKP", Some(String("Ed25519"))) => true
    _ => false
  }
  if !supported {
    if kty == "oct" ||
      kty == "RSA" ||
      ((kty == "EC" || kty == "OKP") && !(members.get("crv") is Some(_))) {
      invalid_key("Expected a public JWK")
    }
    for name in private_member_names {
      if members.contains(name) {
        invalid_key("A key set cannot contain private or symmetric keys")
      }
    }
    return { members: members.copy(), }
  }
  for name in ["kid", "alg", "use"] {
    if optional_string(members, name) is Err(_) {
      invalid_key("The JWK \{name} member must be a string")
    }
  }
  match members.get("key_ops") {
    None => ()
    Some(Array(ops)) =>
      for op in ops {
        guard op is String(_) else {
          invalid_key("The JWK key_ops member must list strings")
        }
      }
    Some(_) => invalid_key("The JWK key_ops member must be an array")
  }
  for name in private_member_names {
    if members.contains(name) {
      invalid_key("A key set cannot contain private or symmetric keys")
    }
  }
  let required : Array[String] = match kty {
    "RSA" => ["n", "e"]
    "EC" => ["x", "y"]
    _ => ["x"]
  }
  for name in required {
    match members.get(name) {
      Some(String(v)) if is_canonical_segment(v) => ()
      _ => invalid_key("The JWK \{name} member must be canonical base64url")
    }
  }
  { members: members.copy(), }
}

///|
/// Read a key set (`{"keys": [...]}`) from a JSON value. Fails with `InvalidKey`
/// when a key is malformed, private or symmetric.
pub fn KeySet::from_json(json : Json) -> @Concurrent.Outcome[KeySet, JoseError] {
  run_jose(() => key_set_from_json(json))
}

///|
/// Parse a key set from JSON text (see `from_json`). Duplicate member names are
/// rejected.
pub fn KeySet::parse(
  text : StringView,
) -> @Concurrent.Outcome[KeySet, JoseError] {
  run_jose(() => {
    guard parse_json_object_text(text) is Some(document) else {
      invalid_key("A key set must be a JSON object without duplicate members")
    }
    key_set_from_json(Json::object(document))
  })
}

///|
/// The keys of the set, in order.
pub fn KeySet::keys(self : KeySet) -> Array[Jwk] {
  self.keys.copy()
}

///|
/// The set as a JSON value.
pub fn KeySet::to_json(self : KeySet) -> Json {
  Json::object(Map([("keys", Json::array(self.keys.map(k => k.to_json())))]))
}

///|
/// The set as compact JSON text.
pub fn KeySet::stringify(self : KeySet) -> String {
  self.to_json().stringify()
}

///|
/// Whether a key can ever be selected: an RSA key, or an EC / OKP key on a
/// registered curve.
fn is_selectable(jwk : Jwk) -> Bool {
  match (jwk.kty(), jwk.crv()) {
    ("RSA", None) => true
    ("EC", Some("P-256" | "P-384" | "P-521")) => true
    ("OKP", Some("Ed25519")) => true
    _ => false
  }
}

///|
/// The keys that fit a selection: the algorithm's key family and curve, the
/// `kid` when one is selected, and `alg`, `use` and `key_ops` members that
/// allow verification with the algorithm.
fn candidates(keys : ArrayView[Jwk], selection : JwkSelection) -> Array[Jwk] {
  let algorithm = selection.algorithm
  if !algorithm.is_asymmetric() {
    return []
  }
  keys
  .iter()
  .filter(key => {
    is_selectable(key) &&
    Some(key.kty()) == algorithm.kty() &&
    key.crv() == algorithm.crv() &&
    (selection.kid is None || key.kid() == selection.kid) &&
    (key.alg() is None || key.alg() == Some(algorithm.name())) &&
    (key.use_() is None || key.use_() == Some("sig")) &&
    (match key.key_ops() {
      None => true
      Some(ops) => ops.contains("verify")
    })
  })
  .collect()
}

///|
fn pick(found : Array[Jwk]) -> Jwk raise JoseError {
  match found.length() {
    0 => raise_reason(KeyNotFound)
    1 => found[0]
    _ => raise_reason(AmbiguousKey)
  }
}

///|
/// The one key that fits `selection` (see `Jwks`). Fails with `KeyNotFound` when
/// none fits and `AmbiguousKey` when several do. Only asymmetric algorithms select
/// keys.
pub fn KeySet::select(
  self : KeySet,
  selection : JwkSelection,
) -> @Concurrent.Outcome[Jwk, JoseError] {
  run_jose(() => pick(candidates(self.keys, selection)))
}

///|
/// Service that resolves the verification key for a selection (Effect
/// `Jwks.Jwks`). A key must fit the algorithm's key family and curve, and its
/// `alg`, `use` and `key_ops` members must allow verification with it. No
/// match fails with `KeyNotFound` and several matches with `AmbiguousKey`.
pub struct Jwks {
  priv resolve_fn : async (JwkSelection) -> @Concurrent.Outcome[
    JwsKey,
    JoseError,
  ]
  priv remote : RemoteKeySet?
}

///|
/// A `Jwks` service from a resolve function (Effect `Jwks.of`).
pub fn Jwks::make(
  resolve : async (JwkSelection) -> @Concurrent.Outcome[JwsKey, JoseError],
) -> Jwks {
  { resolve_fn: resolve, remote: None, }
}

///|
/// Resolve the verification key for `selection`.
pub async fn Jwks::resolve(
  self : Jwks,
  selection : JwkSelection,
) -> @Concurrent.Outcome[JwsKey, JoseError] noraise {
  (self.resolve_fn)(selection) catch {
    err => error_outcome(err, "Jwks.resolve")
  }
}

///|
let jwks_tag : @Layer.ServiceTag[Jwks] = @Layer.ServiceTag::new(
  "effect/jose/Jwks",
)

///|
/// The service tag of `Jwks` in a `@Layer.Context`.
pub fn Jwks::tag() -> @Layer.ServiceTag[Jwks] {
  jwks_tag
}

///|
/// A `Jwks` service for a fixed key set (Effect `Jwks.makeLocal`).
pub fn Jwks::make_local(key_set : KeySet) -> Jwks {
  let keys = key_set.keys.filter(is_selectable)
  Jwks::make(fn(selection) {
    run_jose(() => {
      import_verification_key(
        pick(candidates(keys, selection)),
        selection.algorithm,
      )
    })
  })
}

///|
/// Layer that provides `Jwks` for a fixed key set (Effect `Jwks.layerLocal`).
pub fn[E] Jwks::layer_local(key_set : KeySet) -> @Layer.Layer[E] {
  @Layer.Layer::sync(jwks_tag, () => Jwks::make_local(key_set))
}

///|
/// Options for a remote key set (Effect `Jwks.RemoteOptions`).
pub struct JwksRemoteOptions {
  priv url : String
  priv time_to_live : @Concurrent.Duration
  priv cooldown : @Concurrent.Duration
  priv timeout : @Concurrent.Duration
  priv max_response_bytes : Int32
  priv max_keys : Int32
  priv filter : ((Map[String, Json]) -> Bool)?
}

///|
/// Options for a remote key set.
///
/// - `url`: the HTTPS key-set URL, without credentials or a fragment. Take it from
///   configuration, never from a token.
/// - `time_to_live`: how long a fetched set is used (default 10 minutes).
/// - `cooldown`: minimum time before retrying after a failed fetch, or refetching
///   for an unknown key (default 30 seconds).
/// - `timeout`: bound on the request and reading its body (default 5 seconds).
/// - `max_response_bytes`: maximum body size (default 131072).
/// - `max_keys`: maximum number of keys, counted before filtering (default 64).
/// - `filter`: keeps only the raw key objects it returns `true` for, before the
///   set is validated; it sees members such as `x5c` as the endpoint sent them.
pub fn JwksRemoteOptions::make(
  url : String,
  time_to_live? : @Concurrent.Duration,
  cooldown? : @Concurrent.Duration,
  timeout? : @Concurrent.Duration,
  max_response_bytes? : Int32,
  max_keys? : Int32,
  filter? : (Map[String, Json]) -> Bool,
) -> JwksRemoteOptions {
  {
    url,
    time_to_live: time_to_live.unwrap_or(@Concurrent.Duration::minutes(10L)),
    cooldown: cooldown.unwrap_or(@Concurrent.Duration::seconds(30L)),
    timeout: timeout.unwrap_or(@Concurrent.Duration::seconds(5L)),
    max_response_bytes: max_response_bytes.unwrap_or(131072),
    max_keys: max_keys.unwrap_or(64),
    filter,
  }
}

///|
/// A fetched key set and when it expires.
priv struct Snapshot {
  keys : Array[Jwk]
  expires_at : Int64
}

///|
/// A remote key set with its cache (the state behind `Jwks::make_remote`).
///
/// The set is fetched on first use and reused until `time_to_live` passes.
/// Concurrent callers share one request. A selection that finds no key fetches the
/// set again, at most once per `cooldown`, so rotated keys are picked up without
/// letting unknown `kid`s drive a request per token. A failed fetch fails every
/// caller until `cooldown` passes; there is no fallback to an expired set. Only a
/// 200 response for the configured URL is accepted, so a redirected set is
/// rejected; supply a client that does not follow redirects.
pub struct RemoteKeySet {
  priv url : String
  priv time_to_live_ms : Int64
  priv cooldown_ms : Int64
  priv timeout : @Concurrent.Duration
  priv max_response_bytes : Int32
  priv max_keys : Int32
  priv filter : ((Map[String, Json]) -> Bool)?
  priv client : @Http.HttpClient
  priv clock : @Async.AsyncClock
  priv cache : Ref[Snapshot?]
  priv pending : Ref[@Async.Deferred[Snapshot, JoseError]?]
  priv last_attempt : Ref[Int64?]
  priv last_failed : Ref[Bool]
  priv closed : Ref[Bool]
  priv fetches : Ref[Int32]
}

///|
fn positive_millis(
  name : String,
  d : @Concurrent.Duration,
) -> Int64 raise JoseError {
  match d.to_millis() {
    Some(ms) if ms > 0L && d.is_finite() => ms
    _ => invalid_argument("\{name} must be a finite, positive duration")
  }
}

///|
fn check_url(url : String) -> Unit raise JoseError {
  let parsed = @Http.Url::from_string(url) catch {
    _ =>
      invalid_argument(
        "url must be an HTTPS URL without credentials or a fragment",
      )
  }
  if parsed.protocol != "https:" ||
    parsed.username != "" ||
    parsed.password != "" ||
    parsed.hash != "" ||
    url.contains("#") {
    invalid_argument(
      "url must be an HTTPS URL without credentials or a fragment",
    )
  }
}

///|
/// Build a remote key set over `client`. Fails with `InvalidArgument` for a URL
/// that is not HTTPS or has credentials or a fragment, and for non-positive
/// durations or limits (`cooldown` may be zero). `clock` defaults to the live
/// clock.
pub fn RemoteKeySet::make(
  options : JwksRemoteOptions,
  client : @Http.HttpClient,
  clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[RemoteKeySet, JoseError] {
  run_jose(() => {
    check_url(options.url)
    let time_to_live_ms = positive_millis("time_to_live", options.time_to_live)
    let cooldown_ms = match options.cooldown.to_millis() {
      Some(ms) if ms >= 0L && options.cooldown.is_finite() => ms
      _ => invalid_argument("cooldown must be a finite, non-negative duration")
    }
    ignore(positive_millis("timeout", options.timeout))
    if options.max_response_bytes <= 0 {
      invalid_argument("max_response_bytes must be a positive integer")
    }
    if options.max_keys <= 0 {
      invalid_argument("max_keys must be a positive integer")
    }
    {
      url: options.url,
      time_to_live_ms,
      cooldown_ms,
      timeout: options.timeout,
      max_response_bytes: options.max_response_bytes,
      max_keys: options.max_keys,
      filter: options.filter,
      client,
      clock: clock.unwrap_or(@Async.AsyncClock::live()),
      cache: Ref(None),
      pending: Ref(None),
      last_attempt: Ref(None),
      last_failed: Ref(false),
      closed: Ref(false),
      fetches: Ref(0),
    }
  })
}

///|
fn[A] unavailable(description : String) -> A raise JoseError {
  raise_reason(KeySetUnavailable(description~))
}

///|
/// Fetches and validates the key set once.
async fn RemoteKeySet::fetch(self : RemoteKeySet) -> Snapshot raise JoseError {
  self.fetches.val += 1
  let response = match self.client.get(self.url, accept_json=true) {
    Success(r) => r
    Failure(_) | FailureWithCleanup(_, _) =>
      unavailable("The key set request failed")
    _ => unavailable("The key set request was interrupted")
  }
  if response.status != 200 {
    unavailable("The key set endpoint responded with status \{response.status}")
  }
  if response.request.url != self.url {
    unavailable("The key set response came from another URL")
  }
  let body = Buffer()
  let limit = self.max_response_bytes
  let mut too_large = false
  let read = response
    .stream()
    .run_for_each_while(chunk => {
      if chunk.length() > limit - body.length() {
        too_large = true
        return Success(false)
      }
      body.write_bytesview(chunk)
      Success(true)
    })
  if too_large {
    unavailable("The key set response exceeds \{limit} bytes")
  }
  guard read is Success(_) else { unavailable("The key set response failed") }
  guard parse_json_object(body.to_bytes()) is Some(document) else {
    unavailable("The key set document is invalid")
  }
  let document = match (document.get("keys"), self.filter) {
    (Some(Array(raw)), filter) => {
      if raw.length() > self.max_keys {
        unavailable("The key set has more than \{self.max_keys} keys")
      }
      match filter {
        Some(keep) => {
          let kept = raw.filter(item => {
            match item {
              Object(map) => keep(map)
              _ => false
            }
          })
          let copy = document.copy()
          copy["keys"] = Json::array(kept)
          copy
        }
        None => document
      }
    }
    _ => document
  }
  let key_set = key_set_from_json(Json::object(document)) catch {
    _ => unavailable("The key set document is invalid")
  }
  {
    keys: key_set.keys.filter(is_selectable),
    expires_at: self.clock.now_ms() + self.time_to_live_ms,
  }
}

///|
/// Fetches with the configured timeout.
async fn RemoteKeySet::fetch_bounded(
  self : RemoteKeySet,
) -> @Concurrent.Outcome[Snapshot, JoseError] noraise {
  let out = @Async.timeout_option(
    self.timeout,
    () => run_jose_async(() => self.fetch()),
    clock=self.clock,
  )
  match out {
    Success(Some(snapshot)) => Success(snapshot)
    Success(None) =>
      jose_fail(KeySetUnavailable(description="The key set request timed out"))
    other => recast(other)
  }
}

///|
/// The cached set, or a fresh one. `None` while cooling down, which applies only
/// to unknown-key refetches (`stale` lacked the key) and to retries after a
/// failure.
async fn RemoteKeySet::refresh(
  self : RemoteKeySet,
  now : Int64,
  stale : Snapshot?,
) -> Snapshot? raise JoseError {
  if self.closed.val {
    unavailable("The key set is closed")
  }
  match (self.cache.val, stale) {
    (Some(current), None) if current.expires_at > now => return Some(current)
    (Some(current), Some(old)) if !physical_equal(current, old) &&
      current.expires_at > now => return Some(current)
    _ => ()
  }
  match self.pending.val {
    Some(waiting) =>
      match waiting.wait().to_outcome() {
        Success(snapshot) => return Some(snapshot)
        Failure(e) | FailureWithCleanup(e, _) => raise e
        _ => unavailable("The key set request was interrupted")
      }
    None => ()
  }
  let cooling = match self.last_attempt.val {
    Some(at) => now - at < self.cooldown_ms
    None => false
  }
  if (stale is Some(_) || self.last_failed.val) && cooling {
    return None
  }
  self.last_attempt.val = Some(now)
  let result : @Async.Deferred[Snapshot, JoseError] = @Async.Deferred::new()
  self.pending.val = Some(result)
  defer {
    if !result.is_done() {
      self.last_failed.val = true
      ignore(
        result.fail(
          JoseError(
            reason=KeySetUnavailable(
              description="The key set request was interrupted",
            ),
          ),
        ),
      )
    }
    match self.pending.val {
      Some(p) if physical_equal(p, result) => self.pending.val = None
      _ => ()
    }
  }
  match self.fetch_bounded() {
    Success(snapshot) => {
      self.last_failed.val = false
      if !self.closed.val {
        self.cache.val = Some(snapshot)
      }
      ignore(result.succeed(snapshot))
      Some(snapshot)
    }
    Failure(e) | FailureWithCleanup(e, _) => {
      self.last_failed.val = true
      ignore(result.fail(e))
      raise e
    }
    _ => unavailable("The key set request was interrupted")
  }
}

///|
async fn RemoteKeySet::resolve_jwk_raw(
  self : RemoteKeySet,
  selection : JwkSelection,
) -> Jwk raise JoseError {
  if self.closed.val {
    unavailable("The key set is closed")
  }
  let now = self.clock.now_ms()
  match self.cache.val {
    Some(current) if current.expires_at > now => {
      let found = candidates(current.keys, selection)
      if found.length() > 0 {
        return pick(found)
      }
      // An unknown key may have been rotated in. Refetch, unless cooling down.
      match self.refresh(now, Some(current)) {
        Some(snapshot) => pick(candidates(snapshot.keys, selection))
        None => raise_reason(KeyNotFound)
      }
    }
    _ =>
      match self.refresh(now, None) {
        Some(snapshot) => pick(candidates(snapshot.keys, selection))
        None => unavailable("The key set is cooling down after a failed fetch")
      }
  }
}

///|
/// The JWK that fits `selection`, fetching the set when needed (see
/// `RemoteKeySet`).
pub async fn RemoteKeySet::resolve_jwk(
  self : RemoteKeySet,
  selection : JwkSelection,
) -> @Concurrent.Outcome[Jwk, JoseError] noraise {
  run_jose_async(() => self.resolve_jwk_raw(selection))
}

///|
/// The verification key that fits `selection`, fetching the set when needed.
pub async fn RemoteKeySet::resolve(
  self : RemoteKeySet,
  selection : JwkSelection,
) -> @Concurrent.Outcome[JwsKey, JoseError] noraise {
  run_jose_async(() => {
    import_verification_key(
      self.resolve_jwk_raw(selection),
      selection.algorithm,
    )
  })
}

///|
/// Close the set: a request in flight completes for nobody, and later
/// resolutions fail with `KeySetUnavailable`.
pub fn RemoteKeySet::close(self : RemoteKeySet) -> Unit {
  self.closed.val = true
  self.cache.val = None
  match self.pending.val {
    Some(p) =>
      ignore(
        p.fail(
          JoseError(
            reason=KeySetUnavailable(description="The key set is closed"),
          ),
        ),
      )
    None => ()
  }
}

///|
/// How many fetches have started (for monitoring and tests).
pub fn RemoteKeySet::fetch_count(self : RemoteKeySet) -> Int32 {
  self.fetches.val
}

///|
/// The `Jwks` service over this set.
pub fn RemoteKeySet::to_jwks(self : RemoteKeySet) -> Jwks {
  {
    resolve_fn: async fn(selection) { self.resolve(selection) },
    remote: Some(self),
  }
}

///|
/// A `Jwks` service for a remote key set over `client` (Effect
/// `Jwks.makeRemote`; see `RemoteKeySet` for the caching rules).
pub fn Jwks::make_remote(
  options : JwksRemoteOptions,
  client : @Http.HttpClient,
  clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[Jwks, JoseError] {
  RemoteKeySet::make(options, client, clock?).map(set => set.to_jwks())
}

///|
/// Layer that provides `Jwks` from a remote key set, using the `HttpClient` in the
/// context (Effect `Jwks.layerRemote`). Closing the layer closes the set.
pub fn Jwks::layer_remote(
  options : JwksRemoteOptions,
  clock? : @Async.AsyncClock,
) -> @Layer.Layer[JoseError] {
  @Layer.Layer::scoped(
    jwks_tag,
    fn(context) {
      match context.get(@Http.HttpClient::tag()) {
        Some(client) =>
          RemoteKeySet::make(options, client, clock?).map(set => set.to_jwks())
        None =>
          jose_fail(
            InvalidArgument(
              description="Jwks::layer_remote needs an HttpClient in the context",
            ),
          )
      }
    },
    fn(jwks, _exit) {
      match jwks.remote {
        Some(set) => set.close()
        None => ()
      }
      Ok(())
    },
  )
}
