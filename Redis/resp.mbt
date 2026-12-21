/// - **Overlay**: builder-values — RESP2 encode and incremental decode for Redis commands and replies.

///|
/// A decoded RESP2 value.
#derive(Eq, @debug.Debug)
pub(all) enum RedisValue {
  /// Null bulk string (`$-1`) or null array (`*-1`).
  Null
  /// Simple string (`+OK`).
  Simple(String)
  /// Error reply (`-ERR ...`). `Redis::send` turns this into `RedisError::Command`.
  Error(String)
  /// Integer (`:123`).
  Integer(Int64)
  /// Bulk string. Binary-safe.
  Bulk(Bytes)
  /// Array of values.
  Array(Array[RedisValue])
}

///|
pub impl Show for RedisValue with fn output(self, logger) {
  logger.write_string(redis_value_show(self))
}

///|
pub extend RedisValue with Show::{output, to_string}

///|
fn redis_value_show(value : RedisValue) -> String {
  match value {
    Null => "null"
    Simple(s) => s
    Error(s) => "ERR \{s}"
    Integer(n) => n.to_string()
    Bulk(b) => @utf8.decode(b) catch { _ => "<\{b.length()} bytes>" }
    Array(items) => {
      let sb = StringBuilder()
      sb.write_char('[')
      for i, item in items {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(redis_value_show(item))
      }
      sb.write_char(']')
      sb.to_string()
    }
  }
}

///|
/// The UTF-8 text of a simple or bulk string, or `None` for any other value.
pub fn RedisValue::as_string(self : RedisValue) -> String? {
  match self {
    Simple(s) => Some(s)
    Bulk(b) => Some(@utf8.decode(b)) catch { _ => None }
    _ => None
  }
}

///|
/// The integer, when this value is an `Integer`.
pub fn RedisValue::as_integer(self : RedisValue) -> Int64? {
  match self {
    Integer(n) => Some(n)
    _ => None
  }
}

///|
/// The array, when this value is an `Array`.
pub fn RedisValue::as_array(self : RedisValue) -> Array[RedisValue]? {
  match self {
    Array(items) => Some(items)
    _ => None
  }
}

///|
/// Whether this is a Redis null (`$-1` or `*-1`).
pub fn RedisValue::is_null(self : RedisValue) -> Bool {
  match self {
    Null => true
    _ => false
  }
}

///|
/// A pub/sub message from `SUBSCRIBE` (Effect `RedisMessage`).
#derive(Eq, @debug.Debug)
pub(all) struct RedisMessage {
  channel : String
  message : String
}

///|
/// Encode a Redis command as a RESP2 array of bulk strings.
pub fn encode_command(args : ArrayView[String]) -> Bytes {
  encode_command_bytes(args.map(s => @utf8.encode(s))[:])
}

///|
/// Encode a Redis command whose arguments may contain arbitrary bytes.
pub fn encode_command_bytes(args : ArrayView[Bytes]) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_byte(b'*')
  write_decimal(buf, args.length().to_int64())
  write_crlf(buf)
  for arg in args {
    encode_bulk_into(buf, arg)
  }
  buf.to_bytes()
}

///|
fn encode_bulk_into(buf : @buffer.Buffer, data : Bytes) -> Unit {
  buf.write_byte(b'$')
  write_decimal(buf, data.length().to_int64())
  write_crlf(buf)
  buf.write_bytesview(data)
  write_crlf(buf)
}

///|
fn write_crlf(buf : @buffer.Buffer) -> Unit {
  buf.write_byte(b'\r')
  buf.write_byte(b'\n')
}

///|
fn write_decimal(buf : @buffer.Buffer, n : Int64) -> Unit {
  buf.write_string_utf8(n.to_string())
}

///|
/// Incremental RESP2 reader. Feed socket chunks and pull complete values.
pub struct RespReader {
  priv buf : @buffer.Buffer
  priv mut start : Int32
  priv max_size : Int32
}

///|
/// A new empty reader. `max_size` caps a single value (default 32 MiB).
pub fn RespReader::new(max_size~ : Int32 = 33554432) -> RespReader {
  { buf: @buffer.Buffer(), start: 0, max_size, }
}

///|
/// Append a socket chunk to the unread buffer.
pub fn RespReader::feed(self : RespReader, chunk : Bytes) -> Unit {
  self.compact()
  self.buf.write_bytesview(chunk)
}

///|
fn RespReader::bytes(self : RespReader) -> Bytes {
  self.buf.to_bytes()
}

///|
fn RespReader::compact(self : RespReader) -> Unit {
  if self.start <= 0 {
    return
  }
  let all = self.buf.to_bytes()
  let rest = if self.start >= all.length() {
    b""
  } else {
    all[self.start:all.length()].to_owned()
  }
  self.buf.reset()
  self.buf.write_bytesview(rest)
  self.start = 0
}

///|
/// The next complete value, or `None` if more bytes are needed. Protocol errors
/// are raised as `RedisError::Protocol`.
let max_resp_depth : Int32 = 128

///|
pub fn RespReader::next(self : RespReader) -> RedisValue? raise RedisError {
  let data = self.bytes()
  match parse_value(data, self.start, self.max_size, 0) {
    None => None
    Some((value, next)) => {
      self.start = next
      if self.start > 4096 {
        self.compact()
      }
      Some(value)
    }
  }
}

///|
/// Parse one RESP2 value starting at `pos`. Returns the value and the index
/// after it, or `None` if the buffer is incomplete.
fn parse_value(
  data : Bytes,
  pos : Int32,
  max_size : Int32,
  depth : Int32,
) -> (RedisValue, Int32)? raise RedisError {
  if depth > max_resp_depth {
    raise redis_protocol_error(
      "RESP nesting exceeds max depth \{max_resp_depth}",
    )
  }
  if pos >= data.length() {
    return None
  }
  match data[pos] {
    b'+' => {
      guard parse_line(data, pos + 1, max_size) is Some((text, next)) else {
        return None
      }
      Some((Simple(text), next))
    }
    b'-' => {
      guard parse_line(data, pos + 1, max_size) is Some((text, next)) else {
        return None
      }
      Some((Error(text), next))
    }
    b':' => {
      guard parse_line(data, pos + 1, max_size) is Some((text, next)) else {
        return None
      }
      Some((Integer(parse_resp_int(text)), next))
    }
    b'$' => parse_bulk(data, pos + 1, max_size)
    b'*' => parse_array(data, pos + 1, max_size, depth)
    other =>
      raise redis_protocol_error("unexpected RESP type byte \{other.to_int()}")
  }
}

///|
fn parse_line(
  data : Bytes,
  pos : Int32,
  max_size : Int32,
) -> (String, Int32)? raise RedisError {
  let mut i = pos
  while i + 1 < data.length() {
    if data[i] == b'\r' && data[i + 1] == b'\n' {
      if i - pos > max_size {
        raise redis_protocol_error("RESP line exceeds max size \{max_size}")
      }
      return Some((bytes_to_ascii(data[pos:i].to_owned()), i + 2))
    }
    if i - pos >= max_size {
      raise redis_protocol_error("RESP line exceeds max size \{max_size}")
    }
    i = i + 1
  }
  let avail = data.length() - pos
  if avail > max_size + 1 ||
    (avail == max_size + 1 && data[data.length() - 1] != b'\r') {
    raise redis_protocol_error("RESP line exceeds max size \{max_size}")
  }
  None
}

///|
fn parse_bulk(
  data : Bytes,
  pos : Int32,
  max_size : Int32,
) -> (RedisValue, Int32)? raise RedisError {
  guard parse_line(data, pos, max_size) is Some((len_text, body)) else {
    return None
  }
  let len = parse_resp_int(len_text)
  if len < 0L {
    if len == -1L {
      return Some((Null, body))
    }
    raise redis_protocol_error("invalid RESP bulk length \{len}")
  }
  if len > max_size.to_int64() {
    raise redis_protocol_error("RESP bulk string exceeds max size \{max_size}")
  }
  let n = len.to_int()
  if body + n + 2 > data.length() {
    return None
  }
  if data[body + n] != b'\r' || data[body + n + 1] != b'\n' {
    raise redis_protocol_error("RESP bulk string is missing the trailing CRLF")
  }
  Some((Bulk(data[body:body + n].to_owned()), body + n + 2))
}

///|
fn parse_array(
  data : Bytes,
  pos : Int32,
  max_size : Int32,
  depth : Int32,
) -> (RedisValue, Int32)? raise RedisError {
  guard parse_line(data, pos, max_size) is Some((len_text, next)) else {
    return None
  }
  let len = parse_resp_int(len_text)
  if len < 0L {
    if len == -1L {
      return Some((Null, next))
    }
    raise redis_protocol_error("invalid RESP array length \{len}")
  }
  if len > max_size.to_int64() {
    raise redis_protocol_error("RESP array exceeds max size \{max_size}")
  }
  let n = len.to_int()
  let items : Array[RedisValue] = []
  let mut cur = next
  let mut i = 0
  while i < n {
    match parse_value(data, cur, max_size, depth + 1) {
      None => return None
      Some((value, after)) => {
        items.push(value)
        cur = after
      }
    }
    i = i + 1
  }
  Some((Array(items), cur))
}

///|
fn parse_resp_int(text : String) -> Int64 raise RedisError {
  @string.parse_int64(text) catch {
    _ => raise redis_protocol_error("invalid RESP integer: \{text}")
  }
}

///|
fn bytes_to_ascii(data : Bytes) -> String raise RedisError {
  @utf8.decode(data) catch {
    _ => raise redis_protocol_error("RESP line is not valid UTF-8")
  }
}

///|
/// Decode one complete RESP2 value from `data`. Fails if the buffer is
/// incomplete or contains trailing bytes after the value.
pub fn decode_value(data : Bytes) -> RedisValue raise RedisError {
  match parse_value(data, 0, 33554432, 0) {
    None => raise redis_protocol_error("incomplete RESP value")
    Some((value, next)) => {
      if next != data.length() {
        raise redis_protocol_error("trailing bytes after RESP value")
      }
      value
    }
  }
}
