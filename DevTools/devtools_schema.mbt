/// - **Overlay**: codec-boundary — Effect devtools wire protocol (Request/Response, Span, SpanEvent, metrics) with an Effect-byte-compatible JSON codec (Effect DevToolsSchema).

///|
/// A devtools message failed to decode: `path` locates the offending value
/// (`$` is the message root, as in `$.status.startTime`).
#derive(Eq, @debug.Debug)
pub(all) suberror DevToolsSchemaError {
  DevToolsSchemaError(path~ : String, message~ : String)
}

///|
pub impl Show for DevToolsSchemaError with fn output(self, logger) {
  let DevToolsSchemaError(path~, message~) = self
  logger.write_string("DevToolsSchemaError at \{path}: \{message}")
}

///|
pub extend DevToolsSchemaError with Show::{output}

///|
/// One reason of a failed span exit (Effect `Cause.Reason` as encoded by
/// `Schema.Exit`): a typed failure, a defect, or an interruption. Failure and
/// defect values are arbitrary JSON (Effect encodes an `Error` as
/// `{name, message, stack}`).
#derive(Eq, @debug.Debug)
pub(all) enum CauseReason {
  Fail(Json)
  Die(Json)
  Interrupt(fiber_id~ : Int64?)
}

///|
/// The exit of an ended span. Success values are dropped on the wire (Effect
/// encodes `Exit.asVoid`, so `value` is always `null`).
#derive(Eq, @debug.Debug)
pub(all) enum SpanExit {
  ExitSuccess
  ExitFailure(Array[CauseReason])
}

///|
/// Map an `@Concurrent.ExitStatus` to its devtools exit: a failure message
/// becomes `Fail(message)`, a defect becomes `Die({name, message, stack})`
/// with the defect location as `stack`, and an interruption has no fiber id.
pub fn SpanExit::from_exit_status(status : @Concurrent.ExitStatus) -> SpanExit {
  match status {
    Succeeded => ExitSuccess
    Failed(message) => ExitFailure([Fail(Json::string(message))])
    Defected(defect) => {
      let fields : Map[String, Json] = {
        "name": Json::string("Error"),
        "message": Json::string(defect.message),
      }
      if defect.location != "" {
        fields["stack"] = Json::string(defect.location)
      }
      ExitFailure([Die(Json::object(fields))])
    }
    Interrupted(_) => ExitFailure([Interrupt(fiber_id=None)])
  }
}

///|
/// Map this devtools exit back to an `@Concurrent.ExitStatus`, from its first
/// reason: `Fail` becomes `Failed` (a JSON string as is, other JSON
/// stringified), `Die` becomes `Defected` (an Error object's `message` and
/// `stack`), `Interrupt` becomes `Interrupted`.
pub fn SpanExit::to_exit_status(self : SpanExit) -> @Concurrent.ExitStatus {
  match self {
    ExitSuccess | ExitFailure([]) => Succeeded
    ExitFailure([Fail(value), ..]) => Failed(json_text(value))
    ExitFailure([Die(value), ..]) =>
      match value {
        Object(fields) => {
          let message = match fields.get("message") {
            Some(String(m)) => m
            _ => value.stringify()
          }
          let location = match fields.get("stack") {
            Some(String(s)) => s
            _ => ""
          }
          Defected({ message, location, })
        }
        _ => Defected({ message: json_text(value), location: "", })
      }
    ExitFailure([Interrupt(..), ..]) =>
      Interrupted(UserRequested("span interrupted"))
  }
}

///|
fn json_text(value : Json) -> String {
  match value {
    String(s) => s
    _ => value.stringify()
  }
}

///|
/// Status of a devtools span; times are epoch nanoseconds (Effect
/// `SpanStatusStarted` / `SpanStatusEnded`, encoded as decimal strings).
#derive(Eq, @debug.Debug)
pub(all) enum SpanStatus {
  Started(start_time~ : Int64)
  Ended(start_time~ : Int64, end_time~ : Int64, exit~ : SpanExit)
}

///|
/// Parent span context created outside the devtools span tree (Effect
/// `DevToolsSchema.ExternalSpan`).
#derive(Eq, @debug.Debug)
pub(all) struct ExternalSpan {
  span_id : String
  trace_id : String
  sampled : Bool
}

///|
/// A span mirrored to devtools (Effect `DevToolsSchema.Span`). `attributes`
/// keep their order and carry arbitrary JSON values.
#derive(Eq, @debug.Debug)
pub(all) struct Span {
  span_id : String
  trace_id : String
  name : String
  sampled : Bool
  attributes : Array[(String, Json)]
  status : SpanStatus
  parent : ParentSpan?
}

///|
/// Parent of a devtools span: a full span payload or an external context
/// (Effect `DevToolsSchema.ParentSpan`).
#derive(Eq, @debug.Debug)
pub(all) enum ParentSpan {
  Local(Span)
  External(ExternalSpan)
}

///|
/// A named event recorded on a span (Effect `DevToolsSchema.SpanEvent`);
/// `start_time` is in epoch nanoseconds.
#derive(Eq, @debug.Debug)
pub(all) struct SpanEvent {
  trace_id : String
  span_id : String
  name : String
  start_time : Int64
  attributes : Array[(String, Json)]?
}

///|
/// A number that Effect encodes either as a JSON number or, for `bigint`
/// metrics, as a decimal string (Effect `Union([Number, BigInt])`).
#derive(Eq, @debug.Debug)
pub(all) enum MetricNumber {
  Number(Double)
  BigInt(BigInt)
}

///|
/// A metric snapshot in a `MetricsSnapshot` (Effect `DevToolsSchema.Metric`:
/// `Counter`, `Frequency`, `Gauge`, `Histogram` and `Summary`). Histogram
/// buckets are cumulative `(upper bound, count)` pairs; summary quantiles have
/// no value until a sample is observed.
#derive(Eq, @debug.Debug)
pub(all) enum Metric {
  Counter(
    id~ : String,
    description~ : String?,
    attributes~ : Array[(String, String)]?,
    count~ : MetricNumber,
    incremental~ : Bool,
  )
  Frequency(
    id~ : String,
    description~ : String?,
    attributes~ : Array[(String, String)]?,
    occurrences~ : Array[(String, Int64)],
  )
  Gauge(
    id~ : String,
    description~ : String?,
    attributes~ : Array[(String, String)]?,
    value~ : MetricNumber,
  )
  Histogram(
    id~ : String,
    description~ : String?,
    attributes~ : Array[(String, String)]?,
    buckets~ : Array[(Double, Int64)],
    count~ : Int64,
    min~ : Double,
    max~ : Double,
    sum~ : Double,
  )
  Summary(
    id~ : String,
    description~ : String?,
    attributes~ : Array[(String, String)]?,
    quantiles~ : Array[(Double, Double?)],
    count~ : Int64,
    min~ : Double,
    max~ : Double,
    sum~ : Double,
  )
}

///|
/// Return the metric identifier (its name).
pub fn Metric::id(self : Metric) -> String {
  match self {
    Counter(id~, ..)
    | Frequency(id~, ..)
    | Gauge(id~, ..)
    | Histogram(id~, ..)
    | Summary(id~, ..) => id
  }
}

///|
/// A message from a devtools client to the server (Effect
/// `DevToolsSchema.Request`). `DevToolsServer` answers `Ping` itself and
/// delivers only the other variants to its handlers.
#derive(Eq, @debug.Debug)
pub(all) enum Request {
  Ping
  Span(Span)
  SpanEvent(SpanEvent)
  MetricsSnapshot(Array[Metric])
}

///|
/// A message from the devtools server to a client (Effect
/// `DevToolsSchema.Response`): a heartbeat reply or a request for a metrics
/// snapshot.
#derive(Eq, @debug.Debug)
pub(all) enum Response {
  Pong
  MetricsRequest
}

// ---------------------------------------------------------------------------
// Encoding. Object keys follow Effect's struct field order, so the output of
// `encode` is byte-identical to `JSON.stringify` of Effect's
// `Schema.encodeSync(Schema.toCodecJson(DevToolsSchema.Request))`.

///|
fn tagged(tag : String, fields : ArrayView[(String, Json)]) -> Json {
  let m : Map[String, Json] = { "_tag": Json::string(tag) }
  for field in fields {
    m[field.0] = field.1
  }
  Json::object(m)
}

///|
fn bigint_json(n : Int64) -> Json {
  Json::string(n.to_string())
}

///|
fn exit_to_json(exit : SpanExit) -> Json {
  match exit {
    ExitSuccess => tagged("Success", [("value", Json::null())])
    ExitFailure(reasons) => {
      let cause : Array[Json] = []
      for reason in reasons {
        cause.push(
          match reason {
            Fail(error) => tagged("Fail", [("error", error)])
            Die(defect) => tagged("Die", [("defect", defect)])
            Interrupt(fiber_id~) =>
              tagged("Interrupt", [
                (
                  "fiberId",
                  match fiber_id {
                    Some(id) => Json::number(id.to_double())
                    None => Json::null()
                  },
                ),
              ])
          },
        )
      }
      tagged("Failure", [("cause", Json::array(cause))])
    }
  }
}

///|
fn status_to_json(status : SpanStatus) -> Json {
  match status {
    Started(start_time~) =>
      tagged("Started", [("startTime", bigint_json(start_time))])
    Ended(start_time~, end_time~, exit~) =>
      tagged("Ended", [
        ("startTime", bigint_json(start_time)),
        ("endTime", bigint_json(end_time)),
        ("exit", exit_to_json(exit)),
      ])
  }
}

///|
/// Encode this external span context to its Effect JSON form.
pub fn ExternalSpan::to_json(self : ExternalSpan) -> Json {
  tagged("ExternalSpan", [
    ("spanId", Json::string(self.span_id)),
    ("traceId", Json::string(self.trace_id)),
    ("sampled", Json::boolean(self.sampled)),
  ])
}

///|
pub impl ToJson for ExternalSpan with fn to_json(self) {
  ExternalSpan::to_json(self)
}

///|
/// Encode this span (and its parent chain) to its Effect JSON form.
pub fn Span::to_json(self : Span) -> Json {
  let attrs : Array[Json] = []
  for pair in self.attributes {
    attrs.push(Json::array([Json::string(pair.0), pair.1]))
  }
  let parent = match self.parent {
    None => tagged("None", [])
    Some(Local(span)) => tagged("Some", [("value", span.to_json())])
    Some(External(ext)) => tagged("Some", [("value", ext.to_json())])
  }
  tagged("Span", [
    ("spanId", Json::string(self.span_id)),
    ("traceId", Json::string(self.trace_id)),
    ("name", Json::string(self.name)),
    ("sampled", Json::boolean(self.sampled)),
    ("attributes", Json::array(attrs)),
    ("status", status_to_json(self.status)),
    ("parent", parent),
  ])
}

///|
pub impl ToJson for Span with fn to_json(self) {
  Span::to_json(self)
}

///|
fn record_to_json(pairs : ArrayView[(String, Json)]) -> Json {
  let m : Map[String, Json] = Map([])
  for pair in pairs {
    m[pair.0] = pair.1
  }
  Json::object(m)
}

///|
/// Encode this span event to its Effect JSON form.
pub fn SpanEvent::to_json(self : SpanEvent) -> Json {
  tagged("SpanEvent", [
    ("traceId", Json::string(self.trace_id)),
    ("spanId", Json::string(self.span_id)),
    ("name", Json::string(self.name)),
    ("startTime", bigint_json(self.start_time)),
    (
      "attributes",
      match self.attributes {
        Some(pairs) => record_to_json(pairs)
        None => Json::null()
      },
    ),
  ])
}

///|
pub impl ToJson for SpanEvent with fn to_json(self) {
  SpanEvent::to_json(self)
}

///|
fn metric_number_json(n : MetricNumber) -> Json {
  match n {
    Number(d) => Json::number(d)
    BigInt(b) => Json::string(b.to_string())
  }
}

///|
fn metric_json(
  id : String,
  kind : String,
  description : String?,
  attributes : Array[(String, String)]?,
  state : ArrayView[(String, Json)],
) -> Json {
  let attrs = match attributes {
    Some(pairs) => {
      let m : Map[String, Json] = Map([])
      for pair in pairs {
        m[pair.0] = Json::string(pair.1)
      }
      Json::object(m)
    }
    None => Json::null()
  }
  let st : Map[String, Json] = Map([])
  for field in state {
    st[field.0] = field.1
  }
  Json::object({
    "id": Json::string(id),
    "type": Json::string(kind),
    "description": match description {
      Some(d) => Json::string(d)
      None => Json::null()
    },
    "attributes": attrs,
    "state": Json::object(st),
  })
}

///|
/// Encode this metric snapshot to its Effect JSON form (non-finite numbers
/// become `"NaN"`, `"Infinity"` and `"-Infinity"`, as in Effect).
pub fn Metric::to_json(self : Metric) -> Json {
  match self {
    Counter(id~, description~, attributes~, count~, incremental~) =>
      metric_json(id, "Counter", description, attributes, [
        ("count", metric_number_json(count)),
        ("incremental", Json::boolean(incremental)),
      ])
    Frequency(id~, description~, attributes~, occurrences~) => {
      let pairs : Array[Json] = []
      for pair in occurrences {
        pairs.push(
          Json::array([Json::string(pair.0), Json::number(pair.1.to_double())]),
        )
      }
      metric_json(id, "Frequency", description, attributes, [
        ("occurrences", Json::array(pairs)),
      ])
    }
    Gauge(id~, description~, attributes~, value~) =>
      metric_json(id, "Gauge", description, attributes, [
        ("value", metric_number_json(value)),
      ])
    Histogram(
      id~,
      description~,
      attributes~,
      buckets~,
      count~,
      min~,
      max~,
      sum~,
    ) => {
      let bs : Array[Json] = []
      for bucket in buckets {
        bs.push(
          Json::array([
            Json::number(bucket.0),
            Json::number(bucket.1.to_double()),
          ]),
        )
      }
      metric_json(id, "Histogram", description, attributes, [
        ("buckets", Json::array(bs)),
        ("count", Json::number(count.to_double())),
        ("min", Json::number(min)),
        ("max", Json::number(max)),
        ("sum", Json::number(sum)),
      ])
    }
    Summary(
      id~,
      description~,
      attributes~,
      quantiles~,
      count~,
      min~,
      max~,
      sum~,
    ) => {
      let qs : Array[Json] = []
      for q in quantiles {
        qs.push(
          Json::array([
            Json::number(q.0),
            match q.1 {
              Some(v) => Json::number(v)
              None => Json::null()
            },
          ]),
        )
      }
      metric_json(id, "Summary", description, attributes, [
        ("quantiles", Json::array(qs)),
        ("count", Json::number(count.to_double())),
        ("min", Json::number(min)),
        ("max", Json::number(max)),
        ("sum", Json::number(sum)),
      ])
    }
  }
}

///|
pub impl ToJson for Metric with fn to_json(self) {
  Metric::to_json(self)
}

///|
/// Encode this request to its Effect JSON form.
pub fn Request::to_json(self : Request) -> Json {
  match self {
    Ping => tagged("Ping", [])
    Span(span) => span.to_json()
    SpanEvent(event) => event.to_json()
    MetricsSnapshot(metrics) => {
      let ms : Array[Json] = []
      for metric in metrics {
        ms.push(metric.to_json())
      }
      tagged("MetricsSnapshot", [("metrics", Json::array(ms))])
    }
  }
}

///|
pub impl ToJson for Request with fn to_json(self) {
  Request::to_json(self)
}

///|
/// Encode this request as one compact JSON line (no trailing newline),
/// byte-identical to Effect's encoding.
pub fn Request::encode(self : Request) -> String {
  self.to_json().stringify()
}

///|
/// Encode this response to its Effect JSON form.
pub fn Response::to_json(self : Response) -> Json {
  match self {
    Pong => tagged("Pong", [])
    MetricsRequest => tagged("MetricsRequest", [])
  }
}

///|
pub impl ToJson for Response with fn to_json(self) {
  Response::to_json(self)
}

///|
/// Encode this response as one compact JSON line (no trailing newline),
/// byte-identical to Effect's encoding.
pub fn Response::encode(self : Response) -> String {
  self.to_json().stringify()
}

// ---------------------------------------------------------------------------
// Decoding. Mirrors Effect's `Schema.toCodecJson` decoders: excess object keys
// are ignored, `undefined`-able fields must be present (as `null`), bigints are
// decimal strings, and numbers also accept "NaN", "Infinity" and "-Infinity".

///|
fn schema_fail(path : String, message : String) -> DevToolsSchemaError {
  DevToolsSchemaError(path~, message~)
}

///|
fn as_object(
  json : Json,
  path : String,
) -> Map[String, Json] raise DevToolsSchemaError {
  match json {
    Object(m) => m
    _ => raise schema_fail(path, "expected an object")
  }
}

///|
fn as_array(
  json : Json,
  path : String,
) -> Array[Json] raise DevToolsSchemaError {
  match json {
    Array(a) => a
    _ => raise schema_fail(path, "expected an array")
  }
}

///|
fn field(
  m : Map[String, Json],
  key : String,
  path : String,
) -> Json raise DevToolsSchemaError {
  match m.get(key) {
    Some(v) => v
    None => raise schema_fail(path + "." + key, "missing key")
  }
}

///|
fn string_field(
  m : Map[String, Json],
  key : String,
  path : String,
) -> String raise DevToolsSchemaError {
  match field(m, key, path) {
    String(s) => s
    _ => raise schema_fail(path + "." + key, "expected a string")
  }
}

///|
fn bool_field(
  m : Map[String, Json],
  key : String,
  path : String,
) -> Bool raise DevToolsSchemaError {
  match field(m, key, path) {
    True => true
    False => false
    _ => raise schema_fail(path + "." + key, "expected a boolean")
  }
}

///|
fn tag_of(
  m : Map[String, Json],
  path : String,
) -> String raise DevToolsSchemaError {
  string_field(m, "_tag", path)
}

///|
fn is_decimal_integer(s : String) -> Bool {
  let n = s.length()
  if n == 0 {
    return false
  }
  let start = if s.code_unit_at(0) == '-' { 1 } else { 0 }
  if start == n {
    return false
  }
  for i in start..<n {
    let c = s.code_unit_at(i).to_int()
    if c < '0'.to_int() || c > '9'.to_int() {
      return false
    }
  }
  true
}

///|
/// Parse a string already validated by `is_decimal_integer`.
fn parse_decimal_bigint(s : String) -> BigInt {
  let negative = s.code_unit_at(0) == '-'
  let ten = BigInt::from_int(10)
  let mut acc = BigInt::from_int(0)
  for i in (if negative { 1 } else { 0 })..<s.length() {
    acc = acc * ten +
      BigInt::from_int(s.code_unit_at(i).to_int() - '0'.to_int())
  }
  if negative {
    -acc
  } else {
    acc
  }
}

///|
fn decode_bigint(
  json : Json,
  path : String,
) -> BigInt raise DevToolsSchemaError {
  match json {
    String(s) if is_decimal_integer(s) => parse_decimal_bigint(s)
    String(_) => raise schema_fail(path, "expected a decimal bigint string")
    _ => raise schema_fail(path, "expected a string")
  }
}

///|
let int64_min_big : BigInt = BigInt::from_int64(-9223372036854775807L - 1L)

///|
let int64_max_big : BigInt = BigInt::from_int64(9223372036854775807L)

///|
fn decode_time(json : Json, path : String) -> Int64 raise DevToolsSchemaError {
  let b = decode_bigint(json, path)
  if b < int64_min_big || b > int64_max_big {
    raise schema_fail(path, "timestamp out of the 64-bit range")
  }
  b.to_int64()
}

///|
fn decode_number(
  json : Json,
  path : String,
) -> Double raise DevToolsSchemaError {
  match json {
    Number(d, ..) => d
    String("NaN") => @double.not_a_number
    String("Infinity") => @double.infinity
    String("-Infinity") => @double.neg_infinity
    _ => raise schema_fail(path, "expected a number")
  }
}

///|
fn decode_natural(
  json : Json,
  path : String,
) -> Int64 raise DevToolsSchemaError {
  match json {
    Number(d, ..) if d >= 0.0 && d <= 9007199254740991.0 && d == d.floor() =>
      d.to_int64()
    Number(_, ..) => raise schema_fail(path, "expected a non-negative integer")
    _ => raise schema_fail(path, "expected a number")
  }
}

///|
fn decode_exit(
  json : Json,
  path : String,
) -> SpanExit raise DevToolsSchemaError {
  let m = as_object(json, path)
  match tag_of(m, path) {
    "Success" => ExitSuccess
    "Failure" => {
      let cause_path = path + ".cause"
      let items = as_array(field(m, "cause", path), cause_path)
      let reasons : Array[CauseReason] = []
      for i, item in items {
        let p = "\{cause_path}[\{i}]"
        let r = as_object(item, p)
        reasons.push(
          match tag_of(r, p) {
            "Fail" => Fail(field(r, "error", p))
            "Die" => Die(field(r, "defect", p))
            "Interrupt" =>
              match field(r, "fiberId", p) {
                Null => Interrupt(fiber_id=None)
                Number(d, ..) if d == d.floor() =>
                  Interrupt(fiber_id=Some(d.to_int64()))
                _ =>
                  raise schema_fail(
                    p + ".fiberId",
                    "expected an integer or null",
                  )
              }
            other =>
              raise schema_fail(p + "._tag", "unknown cause reason \{other}")
          },
        )
      }
      ExitFailure(reasons)
    }
    other => raise schema_fail(path + "._tag", "unknown exit \{other}")
  }
}

///|
fn decode_status(
  json : Json,
  path : String,
) -> SpanStatus raise DevToolsSchemaError {
  let m = as_object(json, path)
  match tag_of(m, path) {
    "Started" =>
      Started(
        start_time=decode_time(field(m, "startTime", path), path + ".startTime"),
      )
    "Ended" =>
      Ended(
        start_time=decode_time(field(m, "startTime", path), path + ".startTime"),
        end_time=decode_time(field(m, "endTime", path), path + ".endTime"),
        exit=decode_exit(field(m, "exit", path), path + ".exit"),
      )
    other => raise schema_fail(path + "._tag", "unknown span status \{other}")
  }
}

///|
fn decode_external(
  m : Map[String, Json],
  path : String,
) -> ExternalSpan raise DevToolsSchemaError {
  {
    span_id: string_field(m, "spanId", path),
    trace_id: string_field(m, "traceId", path),
    sampled: bool_field(m, "sampled", path),
  }
}

///|
/// Insert `(key, value)` into a JS `Map`-style entry list: a repeated key keeps
/// its first-insertion position and takes the last value (last write wins).
fn[V] map_entries_set(
  entries : Array[(String, V)],
  key : String,
  value : V,
) -> Unit {
  for i, pair in entries {
    if pair.0 == key {
      entries[i] = (key, value)
      return
    }
  }
  entries.push((key, value))
}

///|
fn decode_span(
  m : Map[String, Json],
  path : String,
) -> Span raise DevToolsSchemaError {
  let attrs_path = path + ".attributes"
  let attributes : Array[(String, Json)] = []
  for i, entry in as_array(field(m, "attributes", path), attrs_path) {
    let p = "\{attrs_path}[\{i}]"
    match entry {
      Array([String(k), v]) => map_entries_set(attributes, k, v)
      _ => raise schema_fail(p, "expected a [string, value] pair")
    }
  }
  let parent_path = path + ".parent"
  let opt = as_object(field(m, "parent", path), parent_path)
  let parent = match tag_of(opt, parent_path) {
    "None" => None
    "Some" => {
      let vp = parent_path + ".value"
      let v = as_object(field(opt, "value", parent_path), vp)
      match tag_of(v, vp) {
        "Span" => Some(Local(decode_span(v, vp)))
        "ExternalSpan" => Some(External(decode_external(v, vp)))
        other => raise schema_fail(vp + "._tag", "unknown parent span \{other}")
      }
    }
    other => raise schema_fail(parent_path + "._tag", "unknown option \{other}")
  }
  {
    span_id: string_field(m, "spanId", path),
    trace_id: string_field(m, "traceId", path),
    name: string_field(m, "name", path),
    sampled: bool_field(m, "sampled", path),
    attributes,
    status: decode_status(field(m, "status", path), path + ".status"),
    parent,
  }
}

///|
fn decode_span_event(
  m : Map[String, Json],
  path : String,
) -> SpanEvent raise DevToolsSchemaError {
  let attributes = match field(m, "attributes", path) {
    Null => None
    Object(obj) => {
      let pairs : Array[(String, Json)] = []
      for k, v in obj {
        pairs.push((k, v))
      }
      Some(pairs)
    }
    _ => raise schema_fail(path + ".attributes", "expected an object or null")
  }
  {
    trace_id: string_field(m, "traceId", path),
    span_id: string_field(m, "spanId", path),
    name: string_field(m, "name", path),
    start_time: decode_time(field(m, "startTime", path), path + ".startTime"),
    attributes,
  }
}

///|
fn decode_metric_number(
  json : Json,
  path : String,
) -> MetricNumber raise DevToolsSchemaError {
  match json {
    Number(d, ..) => Number(d)
    String("NaN" | "Infinity" | "-Infinity") =>
      Number(decode_number(json, path))
    String(_) => BigInt(decode_bigint(json, path))
    _ => raise schema_fail(path, "expected a number or a bigint string")
  }
}

///|
fn decode_metric(
  json : Json,
  path : String,
) -> Metric raise DevToolsSchemaError {
  let m = as_object(json, path)
  let id = string_field(m, "id", path)
  let kind = string_field(m, "type", path)
  let description = match field(m, "description", path) {
    Null => None
    String(s) => Some(s)
    _ => raise schema_fail(path + ".description", "expected a string or null")
  }
  let attributes = match field(m, "attributes", path) {
    Null => None
    Object(obj) => {
      let pairs : Array[(String, String)] = []
      for k, v in obj {
        match v {
          String(s) => pairs.push((k, s))
          _ => raise schema_fail(path + ".attributes." + k, "expected a string")
        }
      }
      Some(pairs)
    }
    _ => raise schema_fail(path + ".attributes", "expected an object or null")
  }
  let sp = path + ".state"
  let state = as_object(field(m, "state", path), sp)
  match kind {
    "Counter" =>
      Counter(
        id~,
        description~,
        attributes~,
        count=decode_metric_number(field(state, "count", sp), sp + ".count"),
        incremental=bool_field(state, "incremental", sp),
      )
    "Frequency" => {
      let op = sp + ".occurrences"
      let occurrences : Array[(String, Int64)] = []
      for i, entry in as_array(field(state, "occurrences", sp), op) {
        let p = "\{op}[\{i}]"
        match entry {
          Array([String(k), n]) =>
            map_entries_set(occurrences, k, decode_natural(n, p + "[1]"))
          _ => raise schema_fail(p, "expected a [string, count] pair")
        }
      }
      Frequency(id~, description~, attributes~, occurrences~)
    }
    "Gauge" =>
      Gauge(
        id~,
        description~,
        attributes~,
        value=decode_metric_number(field(state, "value", sp), sp + ".value"),
      )
    "Histogram" => {
      let bp = sp + ".buckets"
      let buckets : Array[(Double, Int64)] = []
      for i, entry in as_array(field(state, "buckets", sp), bp) {
        let p = "\{bp}[\{i}]"
        match entry {
          Array([b, n]) =>
            buckets.push(
              (decode_number(b, p + "[0]"), decode_natural(n, p + "[1]")),
            )
          _ => raise schema_fail(p, "expected a [boundary, count] pair")
        }
      }
      Histogram(
        id~,
        description~,
        attributes~,
        buckets~,
        count=decode_natural(field(state, "count", sp), sp + ".count"),
        min=decode_number(field(state, "min", sp), sp + ".min"),
        max=decode_number(field(state, "max", sp), sp + ".max"),
        sum=decode_number(field(state, "sum", sp), sp + ".sum"),
      )
    }
    "Summary" => {
      let qp = sp + ".quantiles"
      let quantiles : Array[(Double, Double?)] = []
      for i, entry in as_array(field(state, "quantiles", sp), qp) {
        let p = "\{qp}[\{i}]"
        match entry {
          Array([q, v]) => {
            let qv = decode_number(q, p + "[0]")
            if !(qv >= 0.0 && qv <= 1.0) {
              raise schema_fail(
                p + "[0]",
                "expected a quantile between 0 and 1",
              )
            }
            let value = match v {
              Null => None
              _ => Some(decode_number(v, p + "[1]"))
            }
            quantiles.push((qv, value))
          }
          _ => raise schema_fail(p, "expected a [quantile, value] pair")
        }
      }
      Summary(
        id~,
        description~,
        attributes~,
        quantiles~,
        count=decode_natural(field(state, "count", sp), sp + ".count"),
        min=decode_number(field(state, "min", sp), sp + ".min"),
        max=decode_number(field(state, "max", sp), sp + ".max"),
        sum=decode_number(field(state, "sum", sp), sp + ".sum"),
      )
    }
    other => raise schema_fail(path + ".type", "unknown metric type \{other}")
  }
}

///|
/// Decode a request from its Effect JSON form.
pub fn Request::from_json(json : Json) -> Request raise DevToolsSchemaError {
  let path = "$"
  let m = as_object(json, path)
  match tag_of(m, path) {
    "Ping" => Ping
    "Span" => Span(decode_span(m, path))
    "SpanEvent" => SpanEvent(decode_span_event(m, path))
    "MetricsSnapshot" => {
      let mp = path + ".metrics"
      let metrics : Array[Metric] = []
      for i, item in as_array(field(m, "metrics", path), mp) {
        metrics.push(decode_metric(item, "\{mp}[\{i}]"))
      }
      MetricsSnapshot(metrics)
    }
    other => raise schema_fail(path + "._tag", "unknown request \{other}")
  }
}

///|
fn parse_line(line : StringView) -> Json raise DevToolsSchemaError {
  @json.parse(line) catch {
    err => raise schema_fail("$", "invalid JSON: \{err}")
  }
}

///|
/// Decode a request from one JSON line.
pub fn Request::decode(line : StringView) -> Request raise DevToolsSchemaError {
  Request::from_json(parse_line(line))
}

///|
/// Decode a response from its Effect JSON form.
pub fn Response::from_json(json : Json) -> Response raise DevToolsSchemaError {
  let m = as_object(json, "$")
  match tag_of(m, "$") {
    "Pong" => Pong
    "MetricsRequest" => MetricsRequest
    other => raise schema_fail("$._tag", "unknown response \{other}")
  }
}

///|
/// Decode a response from one JSON line.
pub fn Response::decode(
  line : StringView,
) -> Response raise DevToolsSchemaError {
  Response::from_json(parse_line(line))
}
