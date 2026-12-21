/// - **Overlay**: higher-order — JSON, NDJSON, and JSON-RPC 2.0 wire format serializers and streaming frame parsers.

///|
/// Errors raised while decoding framed or unframed RPC wire payloads.
#derive(Eq, @debug.Debug)
pub(all) suberror RpcSerializationError {
  MaxBufferSizeExceeded(max_buffer_size~ : Int32)
  NdjsonDecodeError(message~ : String)
  JsonDecodeError(message~ : String)
}

///|
/// Human-readable message for an `RpcSerializationError`.
pub fn RpcSerializationError::message(self : RpcSerializationError) -> String {
  match self {
    MaxBufferSizeExceeded(max_buffer_size~) =>
      "RPC serialization buffer exceeded the maximum size of \{max_buffer_size}"
    NdjsonDecodeError(message~) => "NdjsonDecodeError: \{message}"
    JsonDecodeError(message~) => "JsonDecodeError: \{message}"
  }
}

///|
/// Format this error for `Show`.
pub fn RpcSerializationError::output(
  self : RpcSerializationError,
  logger : &Logger,
) -> Unit {
  logger.write_string(self.message())
}

///|
pub impl Show for RpcSerializationError with fn output(self, logger) {
  self.output(logger)
}

///|
/// Stateful wire-format parser/encoder created by an `RpcSerialization`.
pub struct RpcParser {
  priv utf8_tail : Ref[Array[Byte]]
  priv utf8_started : Ref[Bool]
  priv decode_fn : (String) -> Array[Json] raise RpcSerializationError
  priv encode_fn : (Json) -> String?
  priv encode_batch_fn : (ArrayView[Json]) -> String?
  priv encode_client_fn : (FromClient) -> String?
  priv encode_client_batch_fn : (ArrayView[FromClient]) -> String?
  priv decode_client_fn : (String) -> Array[FromClient] raise RpcSerializationError
  priv encode_server_fn : (FromServer) -> String?
  priv encode_server_batch_fn : (ArrayView[FromServer]) -> String?
  priv decode_server_fn : (String) -> Array[FromServer] raise RpcSerializationError
  priv decode_bytes_override : ((Bytes) -> Array[Json] raise RpcSerializationError)?
  priv encode_bytes_override : ((Json) -> Bytes?)?
  priv encode_batch_bytes_override : ((ArrayView[Json]) -> Bytes?)?
  priv encode_client_bytes_override : ((FromClient) -> Bytes?)?
  priv encode_client_batch_bytes_override : ((ArrayView[FromClient]) -> Bytes?)?
  priv decode_client_bytes_override : ((Bytes) -> Array[FromClient] raise RpcSerializationError)?
  priv encode_server_bytes_override : ((FromServer) -> Bytes?)?
  priv encode_server_batch_bytes_override : ((ArrayView[FromServer]) -> Bytes?)?
  priv decode_server_bytes_override : ((Bytes) -> Array[FromServer] raise RpcSerializationError)?
}

///|
/// Start index of an incomplete, still-valid trailing multibyte UTF-8 sequence
/// in BYTES, or the length of BYTES when the input ends on a complete (valid or
/// invalid) sequence. Mirrors the WHATWG UTF-8 decoder used by TextDecoder
/// with stream=true, which keeps such a prefix buffered until the next
/// chunk instead of replacing it.
fn utf8_incomplete_tail_start(bytes : Array[Byte]) -> Int32 {
  let n = bytes.length()
  let is_cont = fn(b : Int32) -> Bool { (b & 0xC0) == 0x80 }
  // Walk back over at most three continuation bytes to find the lead byte.
  let mut lead_idx = -1
  let mut back = 1
  while back <= 4 && back <= n {
    let b = bytes[n - back].to_int()
    if !is_cont(b) {
      lead_idx = n - back
      break
    }
    back += 1
  }
  if lead_idx < 0 {
    return n
  }
  let lead = bytes[lead_idx].to_int()
  let avail = n - lead_idx
  let need = if lead >= 0xC2 && lead <= 0xDF {
    2
  } else if lead >= 0xE0 && lead <= 0xEF {
    3
  } else if lead >= 0xF0 && lead <= 0xF4 {
    4
  } else {
    1
  }
  if need == 1 || avail >= need {
    return n
  }
  if avail >= 2 {
    let c1 = bytes[lead_idx + 1].to_int()
    let (lo, hi) = if lead == 0xE0 {
      (0xA0, 0xBF)
    } else if lead == 0xED {
      (0x80, 0x9F)
    } else if lead == 0xF0 {
      (0x90, 0xBF)
    } else if lead == 0xF4 {
      (0x80, 0x8F)
    } else {
      (0x80, 0xBF)
    }
    if c1 < lo || c1 > hi {
      return n
    }
  }
  if avail >= 3 && !is_cont(bytes[lead_idx + 2].to_int()) {
    return n
  }
  lead_idx
}

///|
fn RpcParser::decode_utf8_incremental(
  self : RpcParser,
  bytes : Bytes,
) -> String {
  let combined : Array[Byte] = self.utf8_tail.val.copy()
  self.utf8_tail.val.clear()
  for b in bytes {
    combined.push(b)
  }
  let n = combined.length()
  if n == 0 {
    return ""
  }
  let complete_len = utf8_incomplete_tail_start(combined)
  if complete_len < n {
    let mut i = complete_len
    while i < n {
      self.utf8_tail.val.push(combined[i])
      i += 1
    }
  }
  if complete_len == 0 {
    return ""
  }
  let chunk_arr : Array[Byte] = []
  let mut i = 0
  while i < complete_len {
    chunk_arr.push(combined[i])
    i += 1
  }
  // Like TextDecoder, decode lossily: invalid byte sequences become U+FFFD
  // (a leading BOM is kept here and handled below).
  let text = @utf8.decode_lossy(
    Bytes::from_array(chunk_arr)[:],
    ignore_bom=true,
  )
  // TextDecoder strips a single leading BOM at the start of the stream.
  let first = !self.utf8_started.val
  self.utf8_started.val = true
  if first && text.length() > 0 && text.code_unit_at(0) == 0xFEFF {
    text[1:].to_owned()
  } else {
    text
  }
}

///|
/// Decode a UTF-8 string chunk into zero or more JSON values.
pub fn RpcParser::decode(
  self : RpcParser,
  data : String,
) -> Array[Json] raise RpcSerializationError {
  (self.decode_fn)(data)
}

///|
/// Decode a `Bytes` chunk into zero or more JSON values, buffering any
/// split trailing multibyte UTF-8 sequence or binary frame across chunks.
pub fn RpcParser::decode_bytes(
  self : RpcParser,
  bytes : Bytes,
) -> Array[Json] raise RpcSerializationError {
  match self.decode_bytes_override {
    Some(f) => f(bytes)
    None => {
      let text = self.decode_utf8_incremental(bytes)
      if text.length() == 0 {
        return []
      }
      (self.decode_fn)(text)
    }
  }
}

///|
/// Encode a single JSON frame.
pub fn RpcParser::encode(self : RpcParser, value : Json) -> String? {
  (self.encode_fn)(value)
}

///|
/// Encode a single JSON frame as wire `Bytes`.
pub fn RpcParser::encode_bytes(self : RpcParser, value : Json) -> Bytes? {
  match self.encode_bytes_override {
    Some(f) => f(value)
    None => (self.encode_fn)(value).map(s => @utf8.encode(s))
  }
}

///|
/// Encode a batch of JSON frames.
pub fn RpcParser::encode_batch(
  self : RpcParser,
  values : ArrayView[Json],
) -> String? {
  (self.encode_batch_fn)(values)
}

///|
/// Encode a batch of JSON frames as wire `Bytes`.
pub fn RpcParser::encode_batch_bytes(
  self : RpcParser,
  values : ArrayView[Json],
) -> Bytes? {
  match self.encode_batch_bytes_override {
    Some(f) => f(values)
    None => (self.encode_batch_fn)(values).map(s => @utf8.encode(s))
  }
}

///|
/// Encode a single `FromClient` message to wire text.
pub fn RpcParser::encode_from_client(
  self : RpcParser,
  msg : FromClient,
) -> String? {
  (self.encode_client_fn)(msg)
}

///|
/// Encode a single `FromClient` message to wire `Bytes`.
pub fn RpcParser::encode_from_client_bytes(
  self : RpcParser,
  msg : FromClient,
) -> Bytes? {
  match self.encode_client_bytes_override {
    Some(f) => f(msg)
    None => (self.encode_client_fn)(msg).map(s => @utf8.encode(s))
  }
}

///|
/// Encode a batch of `FromClient` messages to wire text.
pub fn RpcParser::encode_from_client_batch(
  self : RpcParser,
  msgs : ArrayView[FromClient],
) -> String? {
  (self.encode_client_batch_fn)(msgs)
}

///|
/// Encode a batch of `FromClient` messages to wire `Bytes`.
pub fn RpcParser::encode_from_client_batch_bytes(
  self : RpcParser,
  msgs : ArrayView[FromClient],
) -> Bytes? {
  match self.encode_client_batch_bytes_override {
    Some(f) => f(msgs)
    None => (self.encode_client_batch_fn)(msgs).map(s => @utf8.encode(s))
  }
}

///|
/// Decode a string chunk into zero or more `FromClient` messages.
pub fn RpcParser::decode_from_client(
  self : RpcParser,
  data : String,
) -> Array[FromClient] raise RpcSerializationError {
  (self.decode_client_fn)(data)
}

///|
/// Decode a `Bytes` chunk into zero or more `FromClient` messages.
pub fn RpcParser::decode_from_client_bytes(
  self : RpcParser,
  bytes : Bytes,
) -> Array[FromClient] raise RpcSerializationError {
  match self.decode_client_bytes_override {
    Some(f) => f(bytes)
    None => {
      let text = self.decode_utf8_incremental(bytes)
      if text.length() == 0 {
        return []
      }
      (self.decode_client_fn)(text)
    }
  }
}

///|
/// Encode a single `FromServer` message to wire text.
pub fn RpcParser::encode_from_server(
  self : RpcParser,
  msg : FromServer,
) -> String? {
  (self.encode_server_fn)(msg)
}

///|
/// Encode a single `FromServer` message to wire `Bytes`.
pub fn RpcParser::encode_from_server_bytes(
  self : RpcParser,
  msg : FromServer,
) -> Bytes? {
  match self.encode_server_bytes_override {
    Some(f) => f(msg)
    None => (self.encode_server_fn)(msg).map(s => @utf8.encode(s))
  }
}

///|
/// Encode a batch of `FromServer` messages to wire text.
pub fn RpcParser::encode_from_server_batch(
  self : RpcParser,
  msgs : ArrayView[FromServer],
) -> String? {
  (self.encode_server_batch_fn)(msgs)
}

///|
/// Encode a batch of `FromServer` messages to wire `Bytes`.
pub fn RpcParser::encode_from_server_batch_bytes(
  self : RpcParser,
  msgs : ArrayView[FromServer],
) -> Bytes? {
  match self.encode_server_batch_bytes_override {
    Some(f) => f(msgs)
    None => (self.encode_server_batch_fn)(msgs).map(s => @utf8.encode(s))
  }
}

///|
/// Decode a string chunk into zero or more `FromServer` messages.
pub fn RpcParser::decode_from_server(
  self : RpcParser,
  data : String,
) -> Array[FromServer] raise RpcSerializationError {
  (self.decode_server_fn)(data)
}

///|
/// Decode a `Bytes` chunk into zero or more `FromServer` messages.
pub fn RpcParser::decode_from_server_bytes(
  self : RpcParser,
  bytes : Bytes,
) -> Array[FromServer] raise RpcSerializationError {
  match self.decode_server_bytes_override {
    Some(f) => f(bytes)
    None => {
      let text = self.decode_utf8_incremental(bytes)
      if text.length() == 0 {
        return []
      }
      (self.decode_server_fn)(text)
    }
  }
}

///|
/// Wire serialization format shared by RPC clients and servers (Effect `RpcSerialization`).
pub struct RpcSerialization {
  content_type : String
  includes_framing : Bool
  priv is_binary_format : Bool
  priv is_json_rpc_format : Bool
  priv parser_factory : (((RpcSerializationError) -> Unit)?) -> RpcParser
  /// `Some(fingerprint)` when the schema-dependent holes are SchemaBinary
  /// frames (Effect `codecFor = SchemaBinary.toCodecDirect`).
  priv binary_holes : Bool?
}

///|
/// A fresh hole codec for this serialization (`None`: holes are JSON).
fn RpcSerialization::hole_codec(self : RpcSerialization) -> RpcHoleCodec? {
  self.binary_holes.map(RpcHoleCodec::new)
}

///|
/// Returns `true` when this serialization format encodes native binary frames
/// (such as `RpcSerialization::schema_binary()`).
pub fn RpcSerialization::is_binary(self : RpcSerialization) -> Bool {
  self.is_binary_format
}

///|
/// Create a fresh stateful `RpcParser` for this serialization format.
pub fn RpcSerialization::make_parser(
  self : RpcSerialization,
  on_decode_error? : (RpcSerializationError) -> Unit,
) -> RpcParser {
  (self.parser_factory)(on_decode_error)
}

///|
let default_max_buffer_size : Int32 = 16 * 1024 * 1024

///|
fn find_newline(s : String, start : Int32) -> Int32 {
  let len = s.length()
  let mut i = start
  while i < len {
    if s.code_unit_at(i) == 10 {
      return i
    }
    i += 1
  }
  -1
}

///|
fn slice_str(s : String, start : Int32, end_ : Int32) -> String {
  s[start:end_].to_owned()
}

///|
/// Incremental newline splitter shared by the NDJSON parser and the unframed
/// socket transports. Only the unterminated tail is kept between chunks (in a
/// `StringBuilder`, so appending is amortized O(1)) and only newly arrived
/// text is scanned, so decoding is linear in the input size. A complete line
/// or a pending tail longer than `max` code units (`<= 0` = unbounded) raises
/// `MaxBufferSizeExceeded` and drops the buffered tail.
priv struct LineSplitter {
  pending : StringBuilder
  mut pending_len : Int32
  max : Int32
}

///|
fn LineSplitter::new(max : Int32) -> LineSplitter {
  { pending: StringBuilder(), pending_len: 0, max, }
}

///|
fn LineSplitter::clear(self : LineSplitter) -> Unit {
  self.pending.reset()
  self.pending_len = 0
}

///|
/// Feed `data` and return every completed, non-empty line (without its
/// `\n` and an optional trailing `\r`).
fn LineSplitter::push(
  self : LineSplitter,
  data : String,
) -> Array[String] raise RpcSerializationError {
  let lines : Array[String] = []
  let len = data.length()
  let mut pos = 0
  let mut nl = find_newline(data, pos)
  while nl >= 0 {
    let seg_len = nl - pos
    if self.max > 0 && self.pending_len + seg_len > self.max {
      self.clear()
      raise MaxBufferSizeExceeded(max_buffer_size=self.max)
    }
    let line = if self.pending_len == 0 {
      slice_str(data, pos, nl)
    } else {
      self.pending.write_stringview(data[pos:nl])
      let joined = self.pending.to_string()
      self.clear()
      joined
    }
    let line_len = line.length()
    let line = if line_len > 0 && line.code_unit_at(line_len - 1) == 13 {
      slice_str(line, 0, line_len - 1)
    } else {
      line
    }
    if line.length() > 0 {
      lines.push(line)
    }
    pos = nl + 1
    nl = find_newline(data, pos)
  }
  if pos < len {
    let tail_len = len - pos
    if self.max > 0 && self.pending_len + tail_len > self.max {
      self.clear()
      raise MaxBufferSizeExceeded(max_buffer_size=self.max)
    }
    self.pending.write_stringview(data[pos:len])
    self.pending_len += tail_len
  }
  lines
}

///|
fn is_blank_line(line : String) -> Bool {
  line.iter().all(c => c == ' ' || c == '\t')
}

///|
fn decode_client_frames(
  frames : Array[Json],
) -> Array[FromClient] raise RpcSerializationError {
  let out : Array[FromClient] = []
  for frame in frames {
    match FromClient::from_json(frame) {
      Ok(m) => out.push(m)
      Err(msg) => raise JsonDecodeError(message=msg)
    }
  }
  out
}

///|
fn decode_server_frames(
  frames : Array[Json],
) -> Array[FromServer] raise RpcSerializationError {
  let out : Array[FromServer] = []
  for frame in frames {
    match FromServer::from_json(frame) {
      Ok(m) => out.push(m)
      Err(msg) => raise JsonDecodeError(message=msg)
    }
  }
  out
}

///|
/// Unframed JSON RPC serialization (`application/json`). Encodes batches as
/// JSON arrays and single values as JSON objects.
pub fn RpcSerialization::json() -> RpcSerialization {
  {
    content_type: "application/json",
    includes_framing: false,
    is_binary_format: false,
    is_json_rpc_format: false,
    binary_holes: None,
    parser_factory: _on_err => {
      let decode_fn = fn(
        data : String,
      ) -> Array[Json] raise RpcSerializationError {
        let parsed = @json.parse(data) catch {
          err => raise JsonDecodeError(message=@debug.to_string(err))
        }
        match parsed {
          Array(items) => items
          other => [other]
        }
      }
      {
        utf8_tail: { val: [], },
        utf8_started: { val: false, },
        decode_fn,
        encode_fn: v => Some(v.stringify()),
        // A batch is always a JSON array (even of zero or one message), as in
        // Effect's `RpcSerialization.json`.
        encode_batch_fn: vs => Some(Json::array(vs.to_owned()).stringify()),
        encode_client_fn: m => Some(m.to_json().stringify()),
        encode_client_batch_fn: ms => {
          Some(
            Json::array(ms.iter().map(m => m.to_json()).collect()).stringify(),
          )
        },
        decode_client_fn: data => decode_client_frames(decode_fn(data)),
        encode_server_fn: m => Some(m.to_json().stringify()),
        encode_server_batch_fn: ms => {
          Some(
            Json::array(ms.iter().map(m => m.to_json()).collect()).stringify(),
          )
        },
        decode_server_fn: data => decode_server_frames(decode_fn(data)),
        decode_bytes_override: None,
        encode_bytes_override: None,
        encode_batch_bytes_override: None,
        encode_client_bytes_override: None,
        encode_client_batch_bytes_override: None,
        decode_client_bytes_override: None,
        encode_server_bytes_override: None,
        encode_server_batch_bytes_override: None,
        decode_server_bytes_override: None,
      }
    },
  }
}

///|
/// Streaming newline-delimited JSON serialization (`application/x-ndjson`) with
/// configurable incomplete-frame buffer limit (defaults to 16 MiB; pass `0` or
/// negative for unbounded).
pub fn RpcSerialization::make_ndjson(
  max_buffer_size~ : Int32 = default_max_buffer_size,
) -> RpcSerialization {
  {
    content_type: "application/x-ndjson",
    includes_framing: true,
    is_binary_format: false,
    is_json_rpc_format: false,
    binary_holes: None,
    parser_factory: on_err => {
      let splitter = LineSplitter::new(max_buffer_size)
      let decode_fn = fn(
        data : String,
      ) -> Array[Json] raise RpcSerializationError {
        let items : Array[Json] = []
        for line in splitter.push(data) {
          let parsed_opt : Json? = Some(@json.parse(line)) catch {
            // Like Effect, a line of only spaces and tabs is skipped.
            _ if is_blank_line(line) => None
            err => {
              let nd_err = NdjsonDecodeError(message=@debug.to_string(err))
              match on_err {
                Some(f) => {
                  f(nd_err)
                  None
                }
                None => {
                  splitter.clear()
                  raise nd_err
                }
              }
            }
          }
          if parsed_opt is Some(parsed) {
            items.push(parsed)
          }
        }
        items
      }
      {
        utf8_tail: { val: [], },
        utf8_started: { val: false, },
        decode_fn,
        encode_fn: v => Some(v.stringify() + "\n"),
        encode_batch_fn: vs => {
          if vs.length() == 0 {
            None
          } else {
            let sb = StringBuilder()
            for v in vs {
              sb.write_string(v.stringify())
              sb.write_char('\n')
            }
            Some(sb.to_string())
          }
        },
        encode_client_fn: m => Some(m.to_json().stringify() + "\n"),
        encode_client_batch_fn: ms => {
          if ms.length() == 0 {
            None
          } else {
            let sb = StringBuilder()
            for m in ms {
              sb.write_string(m.to_json().stringify())
              sb.write_char('\n')
            }
            Some(sb.to_string())
          }
        },
        decode_client_fn: data => decode_client_frames(decode_fn(data)),
        encode_server_fn: m => Some(m.to_json().stringify() + "\n"),
        encode_server_batch_fn: ms => {
          if ms.length() == 0 {
            None
          } else {
            let sb = StringBuilder()
            for m in ms {
              sb.write_string(m.to_json().stringify())
              sb.write_char('\n')
            }
            Some(sb.to_string())
          }
        },
        decode_server_fn: data => decode_server_frames(decode_fn(data)),
        decode_bytes_override: None,
        encode_bytes_override: None,
        encode_batch_bytes_override: None,
        encode_client_bytes_override: None,
        encode_client_batch_bytes_override: None,
        decode_client_bytes_override: None,
        encode_server_bytes_override: None,
        encode_server_batch_bytes_override: None,
        decode_server_bytes_override: None,
      }
    },
  }
}

///|
/// Default newline-delimited JSON RPC serialization (`application/x-ndjson`).
pub fn RpcSerialization::ndjson() -> RpcSerialization {
  RpcSerialization::make_ndjson()
}

///|
fn encode_json_rpc_client(msg : FromClient) -> Json? {
  // Key order follows Effect's `encodeJsonRpcMessage`.
  let obj : Map[String, Json] = Map([])
  obj["jsonrpc"] = Json::string("2.0")
  let control = fn(tag : String, request_id : RequestId?) {
    obj["method"] = Json::string("@effect/rpc/\{tag}")
    if request_id is Some(id) {
      obj["params"] = { "requestId": id.to_json() }
    }
    Some(Json::object(obj))
  }
  match msg {
    Request(env) => {
      obj["method"] = Json::string(env.tag)
      obj["params"] = env.payload
      // A JSON-RPC notification is a request without an id.
      if !env.is_notification {
        obj["id"] = env.id.to_json()
      }
      if env.headers.length() > 0 {
        let hdrs : Array[Json] = []
        for pair in env.headers {
          hdrs.push(Json::array([Json::string(pair.0), Json::string(pair.1)]))
        }
        obj["headers"] = Json::array(hdrs)
      }
      if env.discard {
        obj["discard"] = Json::boolean(true)
      }
      if env.trace_id is Some(tid) {
        obj["traceId"] = Json::string(tid)
      }
      if env.span_id is Some(sid) {
        obj["spanId"] = Json::string(sid)
      }
      if env.sampled is Some(s) {
        obj["sampled"] = Json::boolean(s)
      }
      Some(Json::object(obj))
    }
    Ack(request_id~) => control("Ack", Some(request_id))
    Interrupt(request_id~) => control("Interrupt", Some(request_id))
    ClientChunk(request_id~, values~) => {
      obj["method"] = Json::string("@effect/rpc/ClientChunk")
      obj["params"] = {
        "requestId": request_id.to_json(),
        "values": Json::array(values),
      }
      Some(Json::object(obj))
    }
    ClientEnd(request_id~) => control("ClientEnd", Some(request_id))
    Ping => control("Ping", None)
    Eof => control("Eof", None)
    // Effect's encoder has no case for other tags and writes nothing.
    Unexpected(_) => None
  }
}

///|
fn decode_json_rpc_client(
  frame : Json,
  control_messages : Bool,
) -> FromClient raise RpcSerializationError {
  guard frame is Object(obj) else {
    raise JsonDecodeError(
      message="\{json_rpc_invalid_request_prefix}JSON-RPC message must be a JSON object",
    )
  }
  let method_name = match obj.get("method") {
    Some(String(s)) => s
    // Effect decodes an object without `method` as a response, which a
    // server rejects as an unknown request tag.
    None => return Unexpected(json_rpc_response_shape(obj))
    _ =>
      raise JsonDecodeError(
        message="\{json_rpc_invalid_request_prefix}JSON-RPC request missing string 'method'",
      )
  }
  // Like Effect, a `@effect/rpc/*` method is a control message only when the
  // id is absent or null; with an id it is an ordinary request.
  let nullish_id = obj.get("id") is (None | Some(Null))
  if control_messages && nullish_id {
    match method_name {
      "@effect/rpc/Ping" => return Ping
      "@effect/rpc/Eof" => return Eof
      "@effect/rpc/Ack" => {
        let req_id = match obj.get("params") {
          Some(Object(p)) =>
            match p.get("requestId") {
              Some(v) =>
                match RequestId::from_json(v) {
                  Ok(id) => id
                  Err(msg) => raise JsonDecodeError(message=msg)
                }
              None =>
                raise JsonDecodeError(message="JSON-RPC Ack missing requestId")
            }
          _ => raise JsonDecodeError(message="JSON-RPC Ack missing params")
        }
        return Ack(request_id=req_id)
      }
      "@effect/rpc/Interrupt" => {
        let req_id = match obj.get("params") {
          Some(Object(p)) =>
            match p.get("requestId") {
              Some(v) =>
                match RequestId::from_json(v) {
                  Ok(id) => id
                  Err(msg) => raise JsonDecodeError(message=msg)
                }
              None =>
                raise JsonDecodeError(
                  message="JSON-RPC Interrupt missing requestId",
                )
            }
          _ =>
            raise JsonDecodeError(message="JSON-RPC Interrupt missing params")
        }
        return Interrupt(request_id=req_id)
      }
      "@effect/rpc/ClientChunk" =>
        match obj.get("params") {
          Some(Object(p)) => {
            let req_id = match p.get("requestId") {
              Some(v) =>
                match RequestId::from_json(v) {
                  Ok(id) => id
                  Err(msg) => raise JsonDecodeError(message=msg)
                }
              None =>
                raise JsonDecodeError(
                  message="JSON-RPC ClientChunk missing requestId",
                )
            }
            let values = match p.get("values") {
              Some(Array(arr)) => arr
              _ =>
                raise JsonDecodeError(
                  message="JSON-RPC ClientChunk missing values",
                )
            }
            return ClientChunk(request_id=req_id, values~)
          }
          _ =>
            raise JsonDecodeError(message="JSON-RPC ClientChunk missing params")
        }
      "@effect/rpc/ClientEnd" => {
        let req_id = match obj.get("params") {
          Some(Object(p)) =>
            match p.get("requestId") {
              Some(v) =>
                match RequestId::from_json(v) {
                  Ok(id) => id
                  Err(msg) => raise JsonDecodeError(message=msg)
                }
              None =>
                raise JsonDecodeError(
                  message="JSON-RPC ClientEnd missing requestId",
                )
            }
          _ =>
            raise JsonDecodeError(message="JSON-RPC ClientEnd missing params")
        }
        return ClientEnd(request_id=req_id)
      }
      _ =>
        // Effect turns any other `@effect/rpc/<Tag>` into `{_tag: Tag}`
        // (with `params.requestId` when present), which its server rejects.
        if method_name.has_prefix(json_rpc_control_prefix) {
          let shape : Map[String, Json] = {
            "_tag": Json::string(
              method_name.unsafe_substring(
                start=json_rpc_control_prefix.length(),
                end=method_name.length(),
              ),
            ),
          }
          if obj.get("params") is Some(Object(p)) &&
            p.get("requestId") is Some(rid) {
            shape["requestId"] = rid
          }
          return Unexpected(Json::object(shape))
        }
    }
  }
  // JSON-RPC 2.0: a notification is a request without an `id` member; a null
  // id is a request (Effect decodes both ids as "").
  let (id, is_notification) = match obj.get("id") {
    None => (RequestId::from_string(""), true)
    Some(Null) => (RequestId::from_string(""), false)
    Some(v) =>
      match RequestId::from_json(v) {
        Ok(rid) => (rid, false)
        Err(msg) =>
          raise JsonDecodeError(
            message="\{json_rpc_invalid_request_prefix}\{msg}",
          )
      }
  }
  let headers : Array[(String, String)] = []
  if obj.get("headers") is Some(Array(entries)) {
    for item in entries {
      if item is Array([String(k), String(v)]) {
        headers.push((k, v))
      }
    }
  }
  let payload = match obj.get("payload") {
    Some(v) => v
    None => obj.get("params").unwrap_or(Json::null())
  }
  let discard = obj.get("discard") is Some(True)
  // Trace context is only taken together with a non-empty span id (Effect).
  let (trace_id, span_id, sampled) = match obj.get("spanId") {
    Some(String(sid)) if sid != "" => {
      let trace_id = match obj.get("traceId") {
        Some(String(s)) => Some(s)
        _ => None
      }
      let sampled = match obj.get("sampled") {
        Some(True) => Some(true)
        Some(False) => Some(false)
        _ => None
      }
      (trace_id, Some(sid), sampled)
    }
    _ => (None, None, None)
  }
  Request({
    id,
    tag: method_name,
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
/// Server-side message for an unknown procedure (see `RpcServer::write`;
/// Effect's `Unknown request tag: <tag>`).
let unknown_procedure_prefix : String = "Unknown request tag: "

///|
/// Effect's `Number(u)` for a JSON value, as used for the JSON-RPC
/// `error.code` (`None` stands for NaN, which `JSON.stringify` writes as null).
fn json_rpc_code_number(v : Json) -> Double? {
  match v {
    Number(n, ..) => Some(n)
    True => Some(1.0)
    False | Null => Some(0.0)
    String(s) => {
      let t = s.trim().to_owned()
      if t == "" {
        Some(0.0)
      } else {
        let parsed : Double? = Some(@string.parse_double(t)) catch { _ => None }
        parsed
      }
    }
    _ => None
  }
}

///|
/// JSON-RPC `error.code` / `error.message` for a failed exit, as Effect's
/// `encodeJsonRpcMessage`: taken from the `code` and `message` properties
/// of the first typed failure when it is an object, else `0` and the
/// serialized cause.
fn json_rpc_failure_code(entries : Array[CauseEntryEncoded]) -> (Json, Json) {
  let mut error : Json? = None
  for entry in entries {
    if entry is Fail(err) {
      error = Some(err)
      break
    }
  }
  let fields = match error {
    Some(Object(o)) => Some(o)
    _ => None
  }
  let code = match fields {
    Some(o) if o.get("code") is Some(c) =>
      match json_rpc_code_number(c) {
        Some(n) => Json::number(n)
        None => Json::null()
      }
    _ => Json::number(0.0)
  }
  let message = match fields {
    Some(o) if o.get("message") is Some(m) => m
    _ => Json::string(Json::array(entries.map(e => e.to_json())).stringify())
  }
  (code, message)
}

///|
fn encode_json_rpc_server(msg : FromServer) -> Json? {
  // Key order follows Effect's `encodeJsonRpcMessage`.
  let obj : Map[String, Json] = Map([])
  obj["jsonrpc"] = Json::string("2.0")
  match msg {
    Exit(request_id~, exit~) => {
      obj["id"] = request_id.to_json()
      match exit {
        Hole(_) => return None
        Success(v) => obj["result"] = v
        Failure(entries) => {
          let (code, message) = json_rpc_failure_code(entries)
          obj["error"] = {
            "_tag": "Cause",
            "code": code,
            "message": message,
            "data": Json::array(entries.map(e => e.to_json())),
          }
        }
      }
      Some(Json::object(obj))
    }
    Chunk(request_id~, values~) => {
      obj["chunk"] = Json::boolean(true)
      obj["id"] = request_id.to_json()
      obj["result"] = Json::array(values)
      Some(Json::object(obj))
    }
    Defect(defect) =>
      match json_rpc_standard_error(defect) {
        // Wire decode failures: JSON-RPC 2.0 §5 standard errors with a null id.
        Some((code, message)) => {
          obj["id"] = Json::null()
          obj["error"] = {
            "code": Json::number(code.to_double()),
            "message": Json::string(message),
          }
          Some(Json::object(obj))
        }
        None => {
          obj["id"] = Json::number(-32603.0)
          obj["error"] = {
            "_tag": "Defect",
            "code": 1,
            "message": "A defect occurred",
            "data": defect,
          }
          Some(Json::object(obj))
        }
      }
    Pong => {
      obj["method"] = Json::string("@effect/rpc/Pong")
      Some(Json::object(obj))
    }
    ClientProtocolError(..) => None
  }
}

///|
/// Method prefix of the RPC control messages carried over JSON-RPC.
let json_rpc_control_prefix : String = "@effect/rpc/"

///|
/// Effect's `decodeJsonRpcMessage` for an object without `method`, as the
/// encoded RPC message it yields (absent members stay absent): a `Defect` for
/// an error tagged `Defect`, a `Chunk` when `chunk` is true, else an `Exit`
/// whose failure is the error's `Cause` data or the whole error as a `Fail`.
/// A missing or null id reads as `""`.
fn json_rpc_response_shape(obj : Map[String, Json]) -> Json {
  let error = obj.get("error")
  let request_id = match obj.get("id") {
    None | Some(Null) => Json::string("")
    Some(v) => v
  }
  let error_tag = match error {
    Some(Object(e)) => e.get("_tag")
    _ => None
  }
  if error_tag is Some(String("Defect")) {
    let out : Map[String, Json] = { "_tag": "Defect" }
    if error is Some(Object(e)) && e.get("data") is Some(d) {
      out["defect"] = d
    }
    return Json::object(out)
  }
  if obj.get("chunk") is Some(True) {
    let out : Map[String, Json] = { "_tag": "Chunk", "requestId": request_id }
    if obj.get("result") is Some(r) {
      out["values"] = r
    }
    return Json::object(out)
  }
  let exit : Map[String, Json] = Map([])
  match error {
    Some(e) if !(e is Null) => {
      exit["_tag"] = Json::string("Failure")
      exit["cause"] = if error_tag is Some(String("Cause")) {
        match e {
          Object(m) => m.get("data").unwrap_or(Json::null())
          _ => Json::null()
        }
      } else {
        Json::array([{ "_tag": "Fail", "error": e }])
      }
    }
    _ => {
      exit["_tag"] = Json::string("Success")
      if obj.get("result") is Some(r) {
        exit["value"] = r
      }
    }
  }
  { "_tag": "Exit", "requestId": request_id, "exit": Json::object(exit) }
}

///|
fn decode_json_rpc_server(
  frame : Json,
  control_messages : Bool,
) -> FromServer raise RpcSerializationError {
  guard frame is Object(obj) else {
    raise JsonDecodeError(message="JSON-RPC response must be a JSON object")
  }
  if control_messages && obj.get("method") is Some(String("@effect/rpc/Pong")) {
    return Pong
  }
  // Same reading as Effect's `decodeJsonRpcMessage`: an error that cannot be
  // attributed to a request (a null-id -32700 / -32600) becomes an `Exit` for
  // request id "", which no call waits for.
  guard json_rpc_response_shape(obj) is Object(shape) else {
    raise JsonDecodeError(message="JSON-RPC response must be a JSON object")
  }
  let request_id = fn() -> RequestId raise RpcSerializationError {
    match shape.get("requestId") {
      Some(v) =>
        match RequestId::from_json(v) {
          Ok(id) => id
          Err(msg) => raise JsonDecodeError(message=msg)
        }
      None => RequestId::from_string("")
    }
  }
  match shape.get("_tag") {
    Some(String("Defect")) =>
      Defect(shape.get("defect").unwrap_or(Json::null()))
    Some(String("Chunk")) => {
      let values = match shape.get("values") {
        Some(Array(arr)) => arr
        Some(v) => [v]
        None => []
      }
      Chunk(request_id=request_id(), values~)
    }
    _ => {
      let exit = match shape.get("exit") {
        Some(Object(e)) => e
        _ => Map([])
      }
      match exit.get("cause") {
        Some(Array(items)) => {
          let entries : Array[CauseEntryEncoded] = []
          for item in items {
            match CauseEntryEncoded::from_json(item) {
              Ok(e) => entries.push(e)
              Err(msg) => raise JsonDecodeError(message=msg)
            }
          }
          Exit(request_id=request_id(), exit=Failure(entries))
        }
        Some(_) =>
          raise JsonDecodeError(
            message="JSON-RPC Cause error data must be an array",
          )
        None =>
          // Json has no undefined: an absent result is null.
          Exit(
            request_id=request_id(),
            exit=Success(exit.get("value").unwrap_or(Json::null())),
          )
      }
    }
  }
}

///|
/// Prefix marking JSON-RPC structural decode failures ("Invalid Request",
/// code -32600) as opposed to JSON parse failures (code -32700).
let json_rpc_invalid_request_prefix : String = "Invalid Request: "

///|
/// Map a protocol defect produced from an `RpcSerializationError` message to the
/// JSON-RPC 2.0 standard error code and message.
fn json_rpc_standard_error(defect : Json) -> (Int32, String)? {
  // Effect's encoded decode errors carry their class name.
  if defect is Object(o) {
    return match o.get("name") {
      Some(String("NdjsonDecodeError")) => Some((-32700, "Parse error"))
      Some(String("JsonRpcDecodeError")) => Some((-32600, "Invalid Request"))
      _ => None
    }
  }
  guard defect is String(s) else { return None }
  if s.has_prefix("JsonDecodeError: \{json_rpc_invalid_request_prefix}") {
    Some((-32600, "Invalid Request"))
  } else if s.has_prefix("JsonDecodeError:") ||
    s.has_prefix("NdjsonDecodeError:") ||
    s.has_prefix("RPC serialization buffer exceeded") {
    Some((-32700, "Parse error"))
  } else {
    None
  }
}

///|
fn json_rpc_invalid_request(detail : String) -> RpcSerializationError {
  JsonDecodeError(message="\{json_rpc_invalid_request_prefix}\{detail}")
}

///|
/// Key correlating a request id with its JSON-RPC batch (numeric and string ids
/// must not collide).
fn json_rpc_batch_key(id : RequestId) -> String {
  match id {
    Numeric(n) => "n:\{n}"
    Text(t) => "s:\{t}"
  }
}

///|
/// Responses of one incoming JSON-RPC batch, released together once every
/// non-notification request in the batch has its `Exit` (JSON-RPC 2.0 §6).
priv struct JsonRpcBatch {
  mut remaining : Int32
  responses : Array[Json]
}

///|
/// Shared stateful parser behind `json_rpc` (unframed) and `nd_json_rpc`
/// (newline framed). `inner` is the plain JSON / NDJSON parser.
fn make_json_rpc_parser(
  inner : RpcParser,
  framed : Bool,
  control_messages : Bool,
  on_err : ((RpcSerializationError) -> Unit)?,
) -> RpcParser {
  let batches : Map[String, JsonRpcBatch] = Map([])
  // Report a malformed message. Without an `on_decode_error` hook the
  // historical lenient behaviour (silently skipping it) is kept.
  let report_invalid = fn(detail : String) {
    if on_err is Some(f) {
      f(json_rpc_invalid_request(detail))
    }
  }
  let decode_item = fn(item : Json) -> FromClient? raise RpcSerializationError {
    guard item is Object(fields) else {
      report_invalid("JSON-RPC message must be a JSON object")
      return None
    }
    // With an `on_decode_error` hook, only objects with a method, result or
    // error are messages (Effect's `isJsonRpcMessage`); without one every
    // object decodes.
    if on_err is Some(_) &&
      !(fields.contains("method") ||
      fields.contains("result") ||
      fields.contains("error")) {
      report_invalid("JSON-RPC message needs a method, result or error")
      return None
    }
    let decoded = decode_json_rpc_client(item, control_messages) catch {
      JsonDecodeError(message~) => {
        let err = if message.has_prefix(json_rpc_invalid_request_prefix) {
          JsonDecodeError(message~)
        } else {
          json_rpc_invalid_request(message)
        }
        match on_err {
          Some(f) => {
            f(err)
            return None
          }
          None => raise err
        }
      }
      err => raise err
    }
    Some(decoded)
  }
  let decode_raw_client = fn(
    frame : Json,
    out : Array[FromClient],
  ) -> Unit raise RpcSerializationError {
    match frame {
      Array(items) => {
        if items.length() == 0 {
          report_invalid("empty JSON-RPC batch")
          return
        }
        let batch : JsonRpcBatch = { remaining: 0, responses: [], }
        for item in items {
          if decode_item(item) is Some(msg) {
            out.push(msg)
            if msg is Request(env) && !env.is_notification {
              batch.remaining += 1
              batches[json_rpc_batch_key(env.id)] = batch
            }
          }
        }
      }
      other => if decode_item(other) is Some(msg) { out.push(msg) }
    }
  }
  let decode_client = fn(
    data : String,
  ) -> Array[FromClient] raise RpcSerializationError {
    let frames : Array[Json] = if framed {
      inner.decode(data)
    } else {
      let parsed : Json = @json.parse(data) catch {
        err => raise JsonDecodeError(message=@debug.to_string(err))
      }
      [parsed]
    }
    let out : Array[FromClient] = []
    for f in frames {
      decode_raw_client(f, out)
    }
    out
  }
  let decode_server = fn(
    data : String,
  ) -> Array[FromServer] raise RpcSerializationError {
    let out : Array[FromServer] = []
    for f in inner.decode(data) {
      match f {
        // A JSON-RPC batch response (one array per NDJSON line when framed).
        Array(items) =>
          for item in items {
            out.push(decode_json_rpc_server(item, control_messages))
          }
        other => out.push(decode_json_rpc_server(other, control_messages))
      }
    }
    out
  }
  // Encode one server message; `Exit`s belonging to an incoming batch are held
  // back until the batch is complete and then released as one JSON array.
  let encode_server_json = fn(m : FromServer) -> (Json, Bool)? {
    if m is Exit(request_id~, ..) {
      let key = json_rpc_batch_key(request_id)
      if batches.get(key) is Some(batch) {
        batches.remove(key)
        if encode_json_rpc_server(m) is Some(j) {
          batch.responses.push(j)
        }
        batch.remaining -= 1
        return if batch.remaining <= 0 {
          Some((Json::array(batch.responses), true))
        } else {
          None
        }
      }
    }
    encode_json_rpc_server(m).map(j => (j, false))
  }
  let encode_server_batch = fn(ms : ArrayView[FromServer]) -> String? {
    let outs : Array[(Json, Bool)] = []
    for m in ms {
      if encode_server_json(m) is Some(o) {
        outs.push(o)
      }
    }
    if outs.length() == 0 {
      return None
    }
    if framed {
      // One NDJSON line per response, also for a released batch (Effect's
      // ndJsonRpc writes every array element on its own line).
      let sb = StringBuilder()
      for o in outs {
        match o {
          (Array(items), true) =>
            if inner.encode_batch(items) is Some(lines) {
              sb.write_string(lines)
            }
          (j, _) => if inner.encode(j) is Some(line) { sb.write_string(line) }
        }
      }
      return Some(sb.to_string())
    }
    if outs.length() == 1 {
      return inner.encode(outs[0].0)
    }
    let flat : Array[Json] = []
    for o in outs {
      match o {
        (Array(items), true) =>
          for item in items {
            flat.push(item)
          }
        (j, _) => flat.push(j)
      }
    }
    inner.encode(Json::array(flat))
  }
  {
    utf8_tail: { val: [], },
    utf8_started: { val: false, },
    decode_fn: data => inner.decode(data),
    encode_fn: v => inner.encode(v),
    encode_batch_fn: vs => inner.encode_batch(vs),
    encode_client_fn: m => {
      match encode_json_rpc_client(m) {
        Some(j) => inner.encode(j)
        None => None
      }
    },
    encode_client_batch_fn: ms => {
      let js : Array[Json] = []
      for m in ms {
        if encode_json_rpc_client(m) is Some(j) {
          js.push(j)
        }
      }
      // As Effect: nothing for an empty batch, one line per message when
      // framed, else a lone message as an object and several as an array.
      match js {
        [] => None
        [j] => inner.encode(j)
        _ =>
          if framed {
            inner.encode_batch(js)
          } else {
            inner.encode(Json::array(js))
          }
      }
    },
    decode_client_fn: decode_client,
    encode_server_fn: m => {
      match encode_server_json(m) {
        Some((Array(items), true)) if framed => inner.encode_batch(items)
        Some((j, _)) => inner.encode(j)
        None => None
      }
    },
    encode_server_batch_fn: encode_server_batch,
    decode_server_fn: decode_server,
    decode_bytes_override: None,
    encode_bytes_override: None,
    encode_batch_bytes_override: None,
    encode_client_bytes_override: None,
    encode_client_batch_bytes_override: None,
    decode_client_bytes_override: None,
    encode_server_bytes_override: None,
    encode_server_batch_bytes_override: None,
    decode_server_bytes_override: None,
  }
}

///|
/// Unframed JSON-RPC 2.0 serialization (`application/json`).
///
/// Incoming batches (JSON arrays) are answered with a single array once every
/// non-notification request in the batch has completed. With
/// `make_parser(on_decode_error=...)`, malformed messages (non-objects, missing
/// `method`, empty batches) are reported as `Invalid Request` errors and
/// skipped instead of failing the whole payload.
pub fn RpcSerialization::json_rpc(
  content_type~ : String = "application/json",
  control_messages~ : Bool = true,
) -> RpcSerialization {
  let base = RpcSerialization::json()
  {
    content_type,
    includes_framing: false,
    is_binary_format: false,
    is_json_rpc_format: true,
    binary_holes: None,
    parser_factory: on_err => {
      make_json_rpc_parser(
        base.make_parser(on_decode_error?=on_err),
        false,
        control_messages,
        on_err,
      )
    },
  }
}

///|
/// Newline-delimited JSON-RPC 2.0 serialization (`application/json-rpc`).
///
/// Each line carries one JSON-RPC message or batch (array); batch semantics and
/// `on_decode_error` handling match `RpcSerialization::json_rpc`.
pub fn RpcSerialization::nd_json_rpc(
  content_type~ : String = "application/json-rpc",
  max_buffer_size~ : Int32 = default_max_buffer_size,
  control_messages~ : Bool = true,
) -> RpcSerialization {
  let base = RpcSerialization::make_ndjson(max_buffer_size~)
  {
    content_type,
    includes_framing: true,
    is_binary_format: false,
    is_json_rpc_format: true,
    binary_holes: None,
    parser_factory: on_err => {
      make_json_rpc_parser(
        base.make_parser(on_decode_error?=on_err),
        true,
        control_messages,
        on_err,
      )
    },
  }
}

///|
/// Effect raises a `SchemaError` for every malformed or oversized frame.
fn map_schema_binary_error(
  err : @Encoding.EncodingError,
) -> RpcSerializationError {
  JsonDecodeError(message=err.message())
}

///|
/// Effect `RpcMessage.EncodedSchema`: every envelope with its holes filled
/// as bytes.
fn rpc_envelope_layout() -> @Encoding.BinaryLayout {
  let s = @Encoding.BinaryLayout::string()
  let id = @Encoding.BinaryLayout::union([s, @Encoding.BinaryLayout::number()])
  let bytes = @Encoding.BinaryLayout::bytes()
  let undefined = @Encoding.BinaryLayout::undefined()
  let tag = fn(name : String) {
    @Encoding.BinaryField::required(
      "_tag",
      @Encoding.BinaryLayout::literal(Json::string(name)),
    )
  }
  let opt = fn(name : String, l : @Encoding.BinaryLayout) {
    @Encoding.BinaryField::optional(
      name,
      @Encoding.BinaryLayout::union([l, undefined]),
    )
  }
  let req = fn(name : String, l : @Encoding.BinaryLayout) {
    @Encoding.BinaryField::required(name, l)
  }
  let lit_true = @Encoding.BinaryLayout::literal(Json::boolean(true))
  @Encoding.BinaryLayout::union([
    @Encoding.BinaryLayout::struct_([
      tag("Request"),
      req("id", id),
      req("tag", s),
      req("payload", bytes),
      req(
        "headers",
        @Encoding.BinaryLayout::array(@Encoding.BinaryLayout::tuple([s, s])),
      ),
      opt("isNotification", lit_true),
      opt("discard", lit_true),
      opt("traceId", s),
      opt("spanId", s),
      opt("sampled", @Encoding.BinaryLayout::boolean()),
    ]),
    @Encoding.BinaryLayout::struct_([tag("Ack"), req("requestId", id)]),
    @Encoding.BinaryLayout::struct_([tag("Interrupt"), req("requestId", id)]),
    @Encoding.BinaryLayout::struct_([tag("Ping")]),
    @Encoding.BinaryLayout::struct_([tag("Eof")]),
    @Encoding.BinaryLayout::struct_([
      tag("Chunk"),
      req("requestId", id),
      req("values", bytes),
    ]),
    @Encoding.BinaryLayout::struct_([
      tag("Exit"),
      req("requestId", id),
      req("exit", bytes),
    ]),
    @Encoding.BinaryLayout::struct_([tag("Defect"), req("defect", bytes)]),
    @Encoding.BinaryLayout::struct_([tag("Pong")]),
  ])
}

///|
let rpc_envelope : @Encoding.BinaryLayout = rpc_envelope_layout()

///|
/// The defect hole (Effect `codecFor(Schema.Defect())`: a JSON leaf).
let rpc_defect_layout : @Encoding.BinaryLayout = @Encoding.BinaryLayout::json()

///|
fn binary_hole_string(bytes : Bytes) -> Json {
  Json::string(@Encoding.Base64::encode(bytes[:]))
}

///|
/// The envelope of a `FromServer` message whose payload holes are filled
/// (`ExitEncoded::Hole`, one base64 chunk value); the defect hole is filled
/// here. `None` for a message the envelope cannot carry.
fn binary_server_envelope(m : FromServer, fingerprint : Bool) -> Json? {
  match m {
    Exit(request_id~, exit=Hole(bytes)) =>
      Some({
        "_tag": "Exit",
        "requestId": request_id.to_json(),
        "exit": binary_hole_string(bytes),
      })
    Chunk(request_id~, values=[String(_) as hole]) =>
      Some({
        "_tag": "Chunk",
        "requestId": request_id.to_json(),
        "values": hole,
      })
    Defect(defect) => {
      let bytes = rpc_defect_layout.codec(fingerprint~).encode(defect) catch {
          _ => return None
        }
      Some({ "_tag": "Defect", "defect": binary_hole_string(bytes) })
    }
    Pong => Some({ "_tag": "Pong" })
    _ => None
  }
}

///|
/// The envelope of a `FromClient` message (its payload hole a base64 string).
fn binary_client_envelope(m : FromClient) -> Json? {
  match m {
    Request(env) =>
      if env.payload is String(_) {
        Some(env.to_json())
      } else {
        None
      }
    Ack(..) | Interrupt(..) | Eof | Ping => Some(m.to_json())
    ClientChunk(..) | ClientEnd(..) | Unexpected(_) => None
  }
}

///|
fn binary_decode_server(
  j : Json,
  fingerprint : Bool,
) -> FromServer raise RpcSerializationError {
  guard j is Object(o) else {
    raise JsonDecodeError(message="FromServer message must be a JSON object")
  }
  let request_id = fn() raise RpcSerializationError {
    match o.get("requestId").map(RequestId::from_json) {
      Some(Ok(id)) => id
      Some(Err(msg)) => raise JsonDecodeError(message=msg)
      None => raise JsonDecodeError(message="missing 'requestId'")
    }
  }
  let hole = fn(key : String) raise RpcSerializationError {
    guard o.get(key) is Some(String(s)) else {
      raise JsonDecodeError(message="missing '\{key}'")
    }
    @Encoding.Base64::decode(s[:]) catch {
      err => raise JsonDecodeError(message=err.message())
    }
  }
  match o.get("_tag") {
    Some(String("Exit")) =>
      Exit(request_id=request_id(), exit=Hole(hole("exit")))
    Some(String("Chunk")) => {
      let id = request_id()
      ignore(hole("values"))
      Chunk(request_id=id, values=[o.get("values").unwrap_or(Json::null())])
    }
    Some(String("Defect")) => {
      let bytes = hole("defect")
      Defect(
        rpc_defect_layout.codec(fingerprint~).decode(bytes[:]) catch {
          err => raise JsonDecodeError(message=err.message())
        },
      )
    }
    Some(String("Pong")) => Pong
    _ => raise JsonDecodeError(message="Unknown FromServer '_tag'")
  }
}

///|
/// Binary RPC serialization using `@Encoding.SchemaBinary`
/// (`application/vnd.effect.rpc+schema-binary`, Effect
/// `RpcSerialization.layerSchemaBinary`), byte-compatible with Effect: each
/// message is a self-delimiting fingerprinted frame of
/// `RpcMessage.EncodedSchema`, whose payload, chunk, exit and defect holes
/// are themselves SchemaBinary frames of the procedure's schemas (filled by
/// `RpcServer` and `RpcClient`). `fingerprint_payloads` frames the holes
/// in fingerprint mode as well. Frames default to a 16 MiB maximum size; pass
/// `0` or a negative size for unbounded. `ClientChunk` / `ClientEnd`
/// (client streams) are not part of Effect's envelope and fail to encode.
pub fn RpcSerialization::schema_binary(
  max_frame_size~ : Int32 = default_max_buffer_size,
  fingerprint_payloads~ : Bool = false,
) -> RpcSerialization {
  let effective_max = if max_frame_size > 0 {
    Some(max_frame_size)
  } else {
    None
  }
  {
    content_type: "application/vnd.effect.rpc+schema-binary",
    includes_framing: true,
    is_binary_format: true,
    is_json_rpc_format: false,
    binary_holes: Some(fingerprint_payloads),
    parser_factory: on_err => {
      let encoder = rpc_envelope.encoder(fingerprint=true)
      let parser = rpc_envelope.parser(
        fingerprint=true,
        max_frame_size?=effective_max,
      )
      let report = fn(e : RpcSerializationError) -> RpcSerializationError {
        if on_err is Some(f) {
          f(e)
        }
        e
      }
      let decode_bytes_fn = fn(
        bytes : Bytes,
      ) -> Array[Json] raise RpcSerializationError {
        if bytes.length() == 0 {
          return []
        }
        parser.feed(bytes[:]) catch {
          err => raise report(map_schema_binary_error(err))
        }
      }
      // Effect UTF-8 encodes string input before parsing it.
      let decode_str_fn = fn(
        data : String,
      ) -> Array[Json] raise RpcSerializationError {
        decode_bytes_fn(@utf8.encode(data))
      }
      let encode_one_bytes = fn(v : Json) -> Bytes? {
        Some(encoder.encode(v)) catch {
          _ => None
        }
      }
      let encode_many_bytes = fn(vs : ArrayView[Json]) -> Bytes? {
        if vs.length() == 0 {
          return None
        }
        Some(encoder.encode_many(vs)) catch {
          _ => None
        }
      }
      let encode_client_bytes = fn(m : FromClient) -> Bytes? {
        binary_client_envelope(m).bind(encode_one_bytes)
      }
      let encode_client_batch_bytes = fn(ms : ArrayView[FromClient]) -> Bytes? {
        let arr : Array[Json] = []
        for m in ms {
          guard binary_client_envelope(m) is Some(j) else { return None }
          arr.push(j)
        }
        encode_many_bytes(arr[:])
      }
      let encode_server_bytes = fn(m : FromServer) -> Bytes? {
        binary_server_envelope(m, fingerprint_payloads).bind(encode_one_bytes)
      }
      let encode_server_batch_bytes = fn(ms : ArrayView[FromServer]) -> Bytes? {
        let arr : Array[Json] = []
        for m in ms {
          guard binary_server_envelope(m, fingerprint_payloads) is Some(j) else {
            return None
          }
          arr.push(j)
        }
        encode_many_bytes(arr[:])
      }
      let decode_server_bytes = fn(
        bytes : Bytes,
      ) -> Array[FromServer] raise RpcSerializationError {
        let out : Array[FromServer] = []
        for j in decode_bytes_fn(bytes) {
          out.push(
            binary_decode_server(j, fingerprint_payloads) catch {
              err => raise report(err)
            },
          )
        }
        out
      }
      // Binary frames are not text: the string forms carry base64.
      let b64 = fn(b : Bytes?) { b.map(x => @Encoding.Base64::encode(x[:])) }
      let unb64 = fn(data : String) -> Bytes raise RpcSerializationError {
        @Encoding.Base64::decode(data[:]) catch {
          err => raise report(JsonDecodeError(message=err.message()))
        }
      }
      {
        utf8_tail: { val: [], },
        utf8_started: { val: false, },
        decode_fn: decode_str_fn,
        encode_fn: v => b64(encode_one_bytes(v)),
        encode_batch_fn: vs => b64(encode_many_bytes(vs)),
        encode_client_fn: m => b64(encode_client_bytes(m)),
        encode_client_batch_fn: ms => b64(encode_client_batch_bytes(ms)),
        decode_client_fn: data => {
          decode_client_frames(decode_bytes_fn(unb64(data)))
        },
        encode_server_fn: m => b64(encode_server_bytes(m)),
        encode_server_batch_fn: ms => b64(encode_server_batch_bytes(ms)),
        decode_server_fn: data => decode_server_bytes(unb64(data)),
        decode_bytes_override: Some(decode_bytes_fn),
        encode_bytes_override: Some(encode_one_bytes),
        encode_batch_bytes_override: Some(encode_many_bytes),
        encode_client_bytes_override: Some(encode_client_bytes),
        encode_client_batch_bytes_override: Some(encode_client_batch_bytes),
        decode_client_bytes_override: Some(bytes => {
          decode_client_frames(decode_bytes_fn(bytes))
        }),
        encode_server_bytes_override: Some(encode_server_bytes),
        encode_server_batch_bytes_override: Some(encode_server_batch_bytes),
        decode_server_bytes_override: Some(decode_server_bytes),
      }
    },
  }
}

///|
let rpc_serialization_tag : @Layer.ServiceTag[RpcSerialization] = @Layer.ServiceTag::new(
  "opraying/concurrent/Rpc/RpcSerialization",
)

///|
/// Service tag under which an `RpcSerialization` is stored in a `@Layer.Context`.
pub fn RpcSerialization::tag() -> @Layer.ServiceTag[RpcSerialization] {
  rpc_serialization_tag
}

///|
/// Layer providing `RpcSerialization::json()`.
pub fn[E] RpcSerialization::layer_json() -> @Layer.Layer[E] {
  @Layer.Layer::succeed(rpc_serialization_tag, RpcSerialization::json())
}

///|
/// Layer providing `RpcSerialization::ndjson()`.
pub fn[E] RpcSerialization::layer_ndjson() -> @Layer.Layer[E] {
  @Layer.Layer::succeed(rpc_serialization_tag, RpcSerialization::ndjson())
}

///|
/// Layer providing `RpcSerialization::make_ndjson(max_buffer_size~)`.
pub fn[E] RpcSerialization::layer_ndjson_with(
  max_buffer_size~ : Int32 = default_max_buffer_size,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(
    rpc_serialization_tag,
    RpcSerialization::make_ndjson(max_buffer_size~),
  )
}

///|
/// Layer providing `RpcSerialization::json_rpc(...)`.
pub fn[E] RpcSerialization::layer_json_rpc(
  content_type~ : String = "application/json",
  control_messages~ : Bool = true,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(
    rpc_serialization_tag,
    RpcSerialization::json_rpc(content_type~, control_messages~),
  )
}

///|
/// Layer providing `RpcSerialization::nd_json_rpc(...)`.
pub fn[E] RpcSerialization::layer_nd_json_rpc(
  content_type~ : String = "application/json-rpc",
  max_buffer_size~ : Int32 = default_max_buffer_size,
  control_messages~ : Bool = true,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(
    rpc_serialization_tag,
    RpcSerialization::nd_json_rpc(
      content_type~,
      max_buffer_size~,
      control_messages~,
    ),
  )
}

///|
/// Layer providing `RpcSerialization::schema_binary(...)`
/// (Effect `RpcSerialization.layerSchemaBinary`).
pub fn[E] RpcSerialization::layer_schema_binary(
  max_frame_size~ : Int32 = default_max_buffer_size,
  fingerprint_payloads~ : Bool = false,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(
    rpc_serialization_tag,
    RpcSerialization::schema_binary(max_frame_size~, fingerprint_payloads~),
  )
}
