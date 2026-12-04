/// - **Overlay**: sum-view — Wire protocol envelopes (FromClient, FromServer, ExitEncoded) and JSON codecs.

///|
/// Identifier correlating RPC requests, stream chunks, exits, acknowledgements,
/// and interrupts across the wire (Effect `RpcMessage.RequestId`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum RequestId {
  Numeric(Int64)
  Text(String)
}

///|
/// Construct a numeric `RequestId`.
pub fn RequestId::from_int64(id : Int64) -> RequestId {
  Numeric(id)
}

///|
/// Construct a string `RequestId`.
pub fn RequestId::from_string(id : String) -> RequestId {
  Text(id)
}

///|
/// Render this `RequestId` as a canonical string key.
pub fn RequestId::to_string(self : RequestId) -> String {
  match self {
    Numeric(n) => n.to_string()
    Text(s) => s
  }
}

///|
/// Encode this `RequestId` as a JSON number or string. Numeric ids beyond
/// 2^53 keep their exact decimal text so they round-trip without precision loss.
pub fn RequestId::to_json(self : RequestId) -> Json {
  match self {
    Numeric(n) =>
      if n > max_safe_json_integer || n < -max_safe_json_integer {
        Json::number(n.to_double(), repr=n.to_string())
      } else {
        Json::number(n.to_double())
      }
    Text(s) => Json::string(s)
  }
}

///|
/// 2^53 - 1: the largest integer a JSON (IEEE-754 double) number holds exactly.
let max_safe_json_integer : Int64 = 9007199254740991L

///|
/// Decode a `RequestId` from a JSON string or an integral JSON number.
/// Fractional, non-finite, or out-of-`Int64`-range numbers are rejected rather
/// than truncated, so two distinct wire ids can never collide.
pub fn RequestId::from_json(json : Json) -> Result[RequestId, String] {
  match json {
    Number(n, repr~) => {
      // Prefer the exact source text when the parser kept it (large integers).
      if repr is Some(text) {
        let exact : Int64? = Some(@string.parse_int64(text)) catch { _ => None }
        if exact is Some(v) {
          return Ok(Numeric(v))
        }
      }
      // [-2^63, 2^63) as doubles; NaN fails every comparison.
      if n >= -9223372036854775808.0 &&
        n < 9223372036854775808.0 &&
        n == n.floor() {
        Ok(Numeric(n.to_int64()))
      } else {
        Err("RequestId number must be an integer within Int64 range")
      }
    }
    String(s) => Ok(Text(s))
    _ => Err("RequestId must be a JSON string or number")
  }
}

///|
/// Format this `RequestId` for `Show`.
pub fn RequestId::output(self : RequestId, logger : &Logger) -> Unit {
  logger.write_string(self.to_string())
}

///|
pub impl Show for RequestId with fn output(self, logger) {
  self.output(logger)
}

///|
/// Transport-encoded RPC request envelope carrying request id, procedure tag,
/// JSON payload, headers, and optional W3C trace context (Effect `RequestEncoded`).
#derive(Eq, @debug.Debug)
pub(all) struct RpcRequestEnvelope {
  id : RequestId
  tag : String
  payload : Json
  headers : Array[(String, String)]
  is_notification : Bool
  discard : Bool
  trace_id : String?
  span_id : String?
  sampled : Bool?
}

///|
/// Construct an `RpcRequestEnvelope`.
pub fn RpcRequestEnvelope::make(
  id~ : RequestId,
  tag~ : String,
  payload~ : Json,
  headers? : ArrayView[(String, String)],
  is_notification~ : Bool = false,
  discard~ : Bool = false,
  trace_id? : String,
  span_id? : String,
  sampled? : Bool,
) -> RpcRequestEnvelope {
  let hdrs : Array[(String, String)] = match headers {
    Some(view) => view.to_owned()
    None => []
  }
  {
    id,
    tag,
    payload,
    headers: hdrs,
    is_notification,
    discard,
    trace_id,
    span_id,
    sampled,
  }
}

///|
/// Return a copy of this envelope with additional or overwritten headers.
pub fn RpcRequestEnvelope::with_headers(
  self : RpcRequestEnvelope,
  extra : @Http.Headers,
) -> RpcRequestEnvelope {
  let merged = @Http.Headers::from_input(self.headers).merge(extra)
  { ..self, headers: merged.to_array(), }
}

///|
/// Encode an `RpcRequestEnvelope` as an Effect-v4-compatible JSON object.
pub fn RpcRequestEnvelope::to_json(self : RpcRequestEnvelope) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["_tag"] = Json::string("Request")
  obj["id"] = self.id.to_json()
  obj["tag"] = Json::string(self.tag)
  obj["payload"] = self.payload
  // Key order follows Effect's RpcClient (trace fields before headers), so
  // the JSON encodings are byte-identical.
  if self.trace_id is Some(tid) {
    obj["traceId"] = Json::string(tid)
  }
  if self.span_id is Some(sid) {
    obj["spanId"] = Json::string(sid)
  }
  if self.sampled is Some(s) {
    obj["sampled"] = Json::boolean(s)
  }
  let hdr_arr : Array[Json] = []
  for pair in self.headers {
    hdr_arr.push(Json::array([Json::string(pair.0), Json::string(pair.1)]))
  }
  obj["headers"] = Json::array(hdr_arr)
  if self.is_notification {
    obj["isNotification"] = Json::boolean(true)
  }
  if self.discard {
    obj["discard"] = Json::boolean(true)
  }
  Json::object(obj)
}

///|
/// Decode an `RpcRequestEnvelope` from a JSON object.
pub fn RpcRequestEnvelope::from_json(
  json : Json,
) -> Result[RpcRequestEnvelope, String] {
  guard json is Object(obj) else {
    return Err("RpcRequestEnvelope must be a JSON object")
  }
  let id = match obj.get("id") {
    Some(v) =>
      match RequestId::from_json(v) {
        Ok(id) => id
        Err(msg) => return Err(msg)
      }
    None => return Err("RpcRequestEnvelope missing 'id'")
  }
  let tag = match obj.get("tag") {
    Some(String(s)) => s
    _ => return Err("RpcRequestEnvelope missing string 'tag'")
  }
  let payload = match obj.get("payload") {
    Some(v) => v
    None => Json::null()
  }
  let headers : Array[(String, String)] = []
  match obj.get("headers") {
    Some(Array(entries)) =>
      for item in entries {
        match item {
          Array([String(k), String(v)]) => headers.push((k, v))
          _ =>
            return Err(
              "RpcRequestEnvelope header entry must be [string, string]",
            )
        }
      }
    None => ()
    _ => return Err("RpcRequestEnvelope 'headers' must be an array")
  }
  let is_notification = match obj.get("isNotification") {
    Some(True) => true
    _ => false
  }
  let discard = match obj.get("discard") {
    Some(True) => true
    _ => false
  }
  let trace_id = match obj.get("traceId") {
    Some(String(s)) => Some(s)
    _ => None
  }
  let span_id = match obj.get("spanId") {
    Some(String(s)) => Some(s)
    _ => None
  }
  let sampled = match obj.get("sampled") {
    Some(True) => Some(true)
    Some(False) => Some(false)
    _ => None
  }
  Ok({
    id,
    tag,
    payload,
    headers,
    is_notification,
    discard,
    trace_id,
    span_id,
    sampled,
  })
}

///|
/// Single failure cause entry in a transport-encoded RPC exit.
#derive(Eq, @debug.Debug)
pub(all) enum CauseEntryEncoded {
  Fail(Json)
  Die(Json)
  Interrupt(Int64?)
}

///|
/// Encode a `CauseEntryEncoded` to Effect-v4 JSON format.
pub fn CauseEntryEncoded::to_json(self : CauseEntryEncoded) -> Json {
  let obj : Map[String, Json] = Map([])
  match self {
    Fail(err) => {
      obj["_tag"] = Json::string("Fail")
      obj["error"] = err
    }
    Die(defect) => {
      obj["_tag"] = Json::string("Die")
      obj["defect"] = defect
    }
    Interrupt(fid) => {
      obj["_tag"] = Json::string("Interrupt")
      obj["fiberId"] = match fid {
        Some(n) => Json::number(n.to_double())
        None => Json::null()
      }
    }
  }
  Json::object(obj)
}

///|
/// Decode a `CauseEntryEncoded` from JSON.
pub fn CauseEntryEncoded::from_json(
  json : Json,
) -> Result[CauseEntryEncoded, String] {
  guard json is Object(obj) else {
    return Err("CauseEntryEncoded must be a JSON object")
  }
  match obj.get("_tag") {
    Some(String("Fail")) => Ok(Fail(obj.get("error").unwrap_or(Json::null())))
    Some(String("Die")) => Ok(Die(obj.get("defect").unwrap_or(Json::null())))
    Some(String("Interrupt")) => {
      let fid = match obj.get("fiberId") {
        Some(Number(n, ..)) => Some(n.to_int64())
        _ => None
      }
      Ok(Interrupt(fid))
    }
    _ => Err("Unknown CauseEntryEncoded '_tag'")
  }
}

///|
/// Transport representation of an RPC terminal exit (Effect `RpcMessage.ExitEncoded`).
#derive(Eq, @debug.Debug)
pub(all) enum ExitEncoded {
  Success(Json)
  Failure(Array[CauseEntryEncoded])
  /// An exit still encoded by a binary serialization's hole codec (the
  /// SchemaBinary frame of `RpcSerialization::schema_binary`'s `exit` bytes).
  /// `RpcServer` produces it and `RpcClient` decodes it with the procedure's
  /// exit schema; its JSON form is the base64 text of the bytes.
  Hole(Bytes)
}

///|
/// Encode an `ExitEncoded` to Effect-v4 JSON format.
pub fn ExitEncoded::to_json(self : ExitEncoded) -> Json {
  let obj : Map[String, Json] = Map([])
  match self {
    Success(value) => {
      obj["_tag"] = Json::string("Success")
      obj["value"] = value
    }
    Failure(entries) => {
      obj["_tag"] = Json::string("Failure")
      let arr : Array[Json] = []
      for entry in entries {
        arr.push(entry.to_json())
      }
      obj["cause"] = Json::array(arr)
    }
    Hole(bytes) => return Json::string(@Encoding.Base64::encode(bytes[:]))
  }
  Json::object(obj)
}

///|
/// Decode an `ExitEncoded` from JSON.
pub fn ExitEncoded::from_json(json : Json) -> Result[ExitEncoded, String] {
  guard json is Object(obj) else {
    return Err("ExitEncoded must be a JSON object")
  }
  match obj.get("_tag") {
    Some(String("Success")) =>
      Ok(Success(obj.get("value").unwrap_or(Json::null())))
    Some(String("Failure")) =>
      match obj.get("cause") {
        Some(Array(items)) => {
          let entries : Array[CauseEntryEncoded] = []
          for item in items {
            match CauseEntryEncoded::from_json(item) {
              Ok(entry) => entries.push(entry)
              Err(msg) => return Err(msg)
            }
          }
          Ok(Failure(entries))
        }
        _ => Err("ExitEncoded Failure missing 'cause' array")
      }
    _ => Err("Unknown ExitEncoded '_tag'")
  }
}

///|
/// Encode a `@Concurrent.Cause[Json]` into an `ExitEncoded::Failure`; defects
/// encode as Effect encodes an `Error` defect: `{"name":"Error","message":...}`.
pub fn ExitEncoded::from_cause(cause : @Concurrent.Cause[Json]) -> ExitEncoded {
  let entries : Array[CauseEntryEncoded] = []
  for r in cause.reasons {
    match r {
      Fail(e) => entries.push(Fail(e))
      Die(d) => entries.push(Die(default_defect_json(d)))
      Interrupt(_) => entries.push(Interrupt(None))
      Cleanup(cf) => entries.push(Die(Json::string(cf.to_string())))
    }
  }
  if entries.length() == 0 {
    entries.push(Die(Json::string("empty failure cause")))
  }
  Failure(entries)
}

///|
/// Encode a `@Concurrent.Outcome[Json, Json]` into an `ExitEncoded`; a defect
/// encodes as Effect encodes an `Error` defect: `{"name":"Error","message":...}`.
pub fn ExitEncoded::from_outcome(
  outcome : @Concurrent.Outcome[Json, Json],
) -> ExitEncoded {
  match outcome {
    Success(v) => Success(v)
    Failure(e) | FailureWithCleanup(e, _) => Failure([Fail(e)])
    Defect(d) => Failure([Die(default_defect_json(d))])
    Interrupted(_) | InterruptedWithCleanup(_, _) => Failure([Interrupt(None)])
  }
}

///|
/// The wire form of a defect without a custom schema: Effect's `Schema.Defect`
/// encoding of an `Error` (`{"name":"Error","message":...}`, the stack, here
/// the location, omitted as Effect omits stacks by default).
fn default_defect_json(d : @Concurrent.Defect) -> Json {
  if d.location == wire_string_defect_location {
    return Json::string(d.message)
  }
  { "name": "Error", "message": Json::string(d.message) }
}

///|
fn encode_defect_json(
  d : @Concurrent.Defect,
  defect_schema : @Schema.Schema[@Concurrent.Defect]?,
) -> Json {
  match defect_schema {
    Some(_) if d.location == wire_string_defect_location =>
      Json::string(d.message)
    Some(ds) =>
      match ds.encode_result(d) {
        Ok(j) => j
        Err(_) => default_defect_json(d)
      }
    None => default_defect_json(d)
  }
}

///|
fn exit_encoded_from_cause_with_defect(
  cause : @Concurrent.Cause[Json],
  defect_schema : @Schema.Schema[@Concurrent.Defect]?,
) -> ExitEncoded {
  let entries : Array[CauseEntryEncoded] = []
  for r in cause.reasons {
    match r {
      Fail(e) => entries.push(Fail(e))
      Die(d) => entries.push(Die(encode_defect_json(d, defect_schema)))
      Interrupt(_) => entries.push(Interrupt(None))
      Cleanup(cf) => entries.push(Die(Json::string(cf.to_string())))
    }
  }
  if entries.length() == 0 {
    entries.push(Die(Json::string("empty failure cause")))
  }
  Failure(entries)
}

///|
fn exit_encoded_from_outcome_with_defect(
  outcome : @Concurrent.Outcome[Json, Json],
  defect_schema : @Schema.Schema[@Concurrent.Defect]?,
) -> ExitEncoded {
  match outcome {
    Success(v) => Success(v)
    Failure(e) | FailureWithCleanup(e, _) => Failure([Fail(e)])
    Defect(d) => Failure([Die(encode_defect_json(d, defect_schema))])
    Interrupted(_) | InterruptedWithCleanup(_, _) => Failure([Interrupt(None)])
  }
}

///|
/// Messages sent from an RPC client to a server (Effect `RpcMessage.FromClientEncoded`).
#derive(Eq, @debug.Debug)
pub(all) enum FromClient {
  Request(RpcRequestEnvelope)
  Ack(request_id~ : RequestId)
  Interrupt(request_id~ : RequestId)
  ClientChunk(request_id~ : RequestId, values~ : Array[Json])
  ClientEnd(request_id~ : RequestId)
  Eof
  Ping
  /// A decoded message that is not a client message, kept as Effect's encoded
  /// form (`{"_tag": ...}`): an unknown `@effect/rpc/*` control method, or a
  /// response-shaped JSON-RPC object read by a server. Like Effect,
  /// `RpcServer::write` answers it with the protocol defect
  /// `Unknown request tag: <tag>`.
  Unexpected(Json)
}

///|
/// Encode a `FromClient` frame to JSON.
pub fn FromClient::to_json(self : FromClient) -> Json {
  match self {
    Request(env) => env.to_json()
    Ack(request_id~) => {
      let obj : Map[String, Json] = Map([])
      obj["_tag"] = Json::string("Ack")
      obj["requestId"] = request_id.to_json()
      Json::object(obj)
    }
    Interrupt(request_id~) => {
      let obj : Map[String, Json] = Map([])
      obj["_tag"] = Json::string("Interrupt")
      obj["requestId"] = request_id.to_json()
      Json::object(obj)
    }
    ClientChunk(request_id~, values~) => {
      let obj : Map[String, Json] = Map([])
      obj["_tag"] = Json::string("ClientChunk")
      obj["requestId"] = request_id.to_json()
      obj["values"] = Json::array(values)
      Json::object(obj)
    }
    ClientEnd(request_id~) => {
      let obj : Map[String, Json] = Map([])
      obj["_tag"] = Json::string("ClientEnd")
      obj["requestId"] = request_id.to_json()
      Json::object(obj)
    }
    Eof => {
      let obj : Map[String, Json] = Map([])
      obj["_tag"] = Json::string("Eof")
      Json::object(obj)
    }
    Ping => {
      let obj : Map[String, Json] = Map([])
      obj["_tag"] = Json::string("Ping")
      Json::object(obj)
    }
    Unexpected(json) => json
  }
}

///|
/// Decode a `FromClient` frame from JSON.
pub fn FromClient::from_json(json : Json) -> Result[FromClient, String] {
  guard json is Object(obj) else {
    return Err("FromClient message must be a JSON object")
  }
  match obj.get("_tag") {
    Some(String("Request")) =>
      match RpcRequestEnvelope::from_json(json) {
        Ok(env) => Ok(Request(env))
        Err(msg) => Err(msg)
      }
    Some(String("Ack")) =>
      match obj.get("requestId") {
        Some(v) =>
          match RequestId::from_json(v) {
            Ok(request_id) => Ok(Ack(request_id~))
            Err(msg) => Err(msg)
          }
        None => Err("Ack missing 'requestId'")
      }
    Some(String("Interrupt")) =>
      match obj.get("requestId") {
        Some(v) =>
          match RequestId::from_json(v) {
            Ok(request_id) => Ok(Interrupt(request_id~))
            Err(msg) => Err(msg)
          }
        None => Err("Interrupt missing 'requestId'")
      }
    Some(String("ClientChunk")) => {
      let request_id = match obj.get("requestId") {
        Some(v) =>
          match RequestId::from_json(v) {
            Ok(id) => id
            Err(msg) => return Err(msg)
          }
        None => return Err("ClientChunk missing 'requestId'")
      }
      let values = match obj.get("values") {
        Some(Array(arr)) => arr
        _ => return Err("ClientChunk missing 'values' array")
      }
      Ok(ClientChunk(request_id~, values~))
    }
    Some(String("ClientEnd")) =>
      match obj.get("requestId") {
        Some(v) =>
          match RequestId::from_json(v) {
            Ok(request_id) => Ok(ClientEnd(request_id~))
            Err(msg) => Err(msg)
          }
        None => Err("ClientEnd missing 'requestId'")
      }
    Some(String("Eof")) => Ok(Eof)
    Some(String("Ping")) => Ok(Ping)
    // Effect decodes any object and its server rejects an unknown tag.
    _ => Ok(Unexpected(json))
  }
}

///|
/// Format this `FromClient` frame for `Show`.
pub fn FromClient::output(self : FromClient, logger : &Logger) -> Unit {
  logger.write_string(@debug.to_string(self))
}

///|
pub impl Show for FromClient with fn output(self, logger) {
  self.output(logger)
}

///|
/// Messages sent from an RPC server to a client (Effect `RpcMessage.FromServerEncoded`).
#derive(Eq, @debug.Debug)
pub(all) enum FromServer {
  Exit(request_id~ : RequestId, exit~ : ExitEncoded)
  Chunk(request_id~ : RequestId, values~ : Array[Json])
  Defect(Json)
  Pong
  ClientProtocolError(error~ : RpcClientError, request_ids~ : Array[RequestId]?)
}

///|
/// Returns `true` when this server message terminates one or all in-flight requests.
pub fn FromServer::is_terminal_response(self : FromServer) -> Bool {
  match self {
    Exit(..) | Defect(_) | ClientProtocolError(..) => true
    Chunk(..) | Pong => false
  }
}

///|
/// Encode a `FromServer` frame to JSON.
pub fn FromServer::to_json(self : FromServer) -> Json {
  let obj : Map[String, Json] = Map([])
  match self {
    Exit(request_id~, exit~) => {
      obj["_tag"] = Json::string("Exit")
      obj["requestId"] = request_id.to_json()
      obj["exit"] = exit.to_json()
    }
    Chunk(request_id~, values~) => {
      obj["_tag"] = Json::string("Chunk")
      obj["requestId"] = request_id.to_json()
      obj["values"] = Json::array(values)
    }
    Defect(defect) => {
      obj["_tag"] = Json::string("Defect")
      obj["defect"] = defect
    }
    Pong => obj["_tag"] = Json::string("Pong")
    ClientProtocolError(error~, request_ids~) => {
      obj["_tag"] = Json::string("ClientProtocolError")
      obj["message"] = Json::string(error.message())
      if request_ids is Some(ids) {
        let arr : Array[Json] = []
        for id in ids {
          arr.push(id.to_json())
        }
        obj["requestIds"] = Json::array(arr)
      }
    }
  }
  Json::object(obj)
}

///|
/// Decode a `FromServer` frame from JSON.
pub fn FromServer::from_json(json : Json) -> Result[FromServer, String] {
  guard json is Object(obj) else {
    return Err("FromServer message must be a JSON object")
  }
  match obj.get("_tag") {
    Some(String("Exit")) => {
      let request_id = match obj.get("requestId") {
        Some(v) =>
          match RequestId::from_json(v) {
            Ok(id) => id
            Err(msg) => return Err(msg)
          }
        None => return Err("Exit missing 'requestId'")
      }
      let exit = match obj.get("exit") {
        Some(v) =>
          match ExitEncoded::from_json(v) {
            Ok(e) => e
            Err(msg) => return Err(msg)
          }
        None => return Err("Exit missing 'exit'")
      }
      Ok(Exit(request_id~, exit~))
    }
    Some(String("Chunk")) => {
      let request_id = match obj.get("requestId") {
        Some(v) =>
          match RequestId::from_json(v) {
            Ok(id) => id
            Err(msg) => return Err(msg)
          }
        None => return Err("Chunk missing 'requestId'")
      }
      let values = match obj.get("values") {
        Some(Array(arr)) => arr
        _ => return Err("Chunk missing 'values' array")
      }
      Ok(Chunk(request_id~, values~))
    }
    Some(String("Defect")) =>
      Ok(Defect(obj.get("defect").unwrap_or(Json::null())))
    Some(String("Pong")) => Ok(Pong)
    Some(String("ClientProtocolError")) => {
      let message = match obj.get("message") {
        Some(String(s)) => s
        _ => "client protocol error"
      }
      let request_ids : Array[RequestId]? = match obj.get("requestIds") {
        Some(Array(arr)) => {
          let ids : Array[RequestId] = []
          for item in arr {
            match RequestId::from_json(item) {
              Ok(id) => ids.push(id)
              Err(msg) => return Err(msg)
            }
          }
          Some(ids)
        }
        _ => None
      }
      Ok(
        ClientProtocolError(
          error=RpcClientError::protocol(message),
          request_ids~,
        ),
      )
    }
    _ => Err("Unknown FromServer '_tag'")
  }
}

///|
/// Format this `FromServer` frame for `Show`.
pub fn FromServer::output(self : FromServer, logger : &Logger) -> Unit {
  logger.write_string(@debug.to_string(self))
}

///|
pub impl Show for FromServer with fn output(self, logger) {
  self.output(logger)
}

///|
/// Namespace helpers and reusable constants matching Effect `RpcMessage`.
pub(all) struct RpcMessage {}

///|
/// Reusable `FromClient::Eof` constant.
pub fn RpcMessage::const_eof() -> FromClient {
  Eof
}

///|
/// Reusable `FromClient::Ping` constant.
pub fn RpcMessage::const_ping() -> FromClient {
  Ping
}

///|
/// Reusable `FromServer::Pong` constant.
pub fn RpcMessage::const_pong() -> FromServer {
  Pong
}

///|
/// Returns `true` when `response` is a terminal server message (`Exit`, `Defect`, or `ClientProtocolError`).
pub fn RpcMessage::is_terminal_response(response : FromServer) -> Bool {
  response.is_terminal_response()
}

///|
/// Construct a terminal `FromServer::Exit` whose cause is a single defect.
pub fn RpcMessage::response_exit_die(
  request_id : RequestId,
  encoded_defect : Json,
) -> FromServer {
  Exit(request_id~, exit=Failure([Die(encoded_defect)]))
}

///|
/// Construct a protocol-level `FromServer::Defect` message.
pub fn RpcMessage::response_defect(encoded_defect : Json) -> FromServer {
  Defect(encoded_defect)
}
