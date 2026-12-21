/// - **Overlay**: c-procedural — PostgreSQL frontend/backend protocol v3 message encoding and incremental, size-limited decoding.

///|
/// Protocol 3.0, as sent in the StartupMessage.
let protocol_version : Int32 = 196608

///|
/// The SSLRequest code (1234.5679).
let ssl_request_code : Int32 = 80877103

///|
/// The CancelRequest code (1234.5678).
let cancel_request_code : Int32 = 80877102

///|
fn protocol_error(message : String) -> @Sql.SqlError {
  @Sql.SqlError::connection(
    "PostgreSQL protocol violation: " + message,
    operation="protocol",
  )
}

///|
/// Writes a NUL-terminated UTF-8 string; an embedded NUL is rejected, since it would
/// silently truncate the value on the server.
fn write_cstring(
  buf : @buffer.Buffer,
  s : StringView,
) -> Unit raise @Sql.SqlError {
  for c in s {
    if c == '\u{0}' {
      raise @Sql.SqlError::make(
        UnknownError(
          @Sql.SqlErrorInfo::make(message="string contains a NUL character"),
        ),
      )
    }
  }
  buf.write_string_utf8(s)
  buf.write_byte(0)
}

///|
fn write_int16(buf : @buffer.Buffer, n : Int32) -> Unit {
  buf.write_byte((n >> 8).to_byte())
  buf.write_byte(n.to_byte())
}

///|
/// Writes an Int16 count; the protocol allows at most 65535 items.
fn write_count16(buf : @buffer.Buffer, n : Int32) -> Unit raise @Sql.SqlError {
  if n > 65535 {
    raise @Sql.SqlError::make(
      UnknownError(
        @Sql.SqlErrorInfo::make(
          message="PostgreSQL allows at most 65535 parameters or columns, got \{n}",
        ),
      ),
    )
  }
  write_int16(buf, n)
}

///|
/// Frames a typed message: tag byte, then Int32 length (including itself), then body.
fn frame(tag : Byte, body : @buffer.Buffer) -> Bytes {
  let out = @buffer.Buffer(capacity=body.length() + 5)
  out.write_byte(tag)
  out.write_int_be(body.length() + 4)
  out.write_bytesview(body.to_bytes())
  out.to_bytes()
}

///|
/// Frames an untyped message (startup, SSL and cancel requests).
fn frame_untyped(body : @buffer.Buffer) -> Bytes {
  let out = @buffer.Buffer(capacity=body.length() + 4)
  out.write_int_be(body.length() + 4)
  out.write_bytesview(body.to_bytes())
  out.to_bytes()
}

///|
/// The StartupMessage with `params` (user, database, options, ...).
pub fn encode_startup(
  params : ArrayView[(String, String)],
) -> Bytes raise @Sql.SqlError {
  let body = @buffer.Buffer()
  body.write_int_be(protocol_version)
  for p in params {
    write_cstring(body, p.0)
    write_cstring(body, p.1)
  }
  body.write_byte(0)
  frame_untyped(body)
}

///|
/// The SSLRequest message.
pub fn encode_ssl_request() -> Bytes {
  let body = @buffer.Buffer()
  body.write_int_be(ssl_request_code)
  frame_untyped(body)
}

///|
/// The CancelRequest for the backend `process_id` with its `secret_key`.
pub fn encode_cancel_request(
  process_id : Int32,
  secret_key : BytesView,
) -> Bytes {
  let body = @buffer.Buffer()
  body.write_int_be(cancel_request_code)
  body.write_int_be(process_id)
  body.write_bytesview(secret_key)
  frame_untyped(body)
}

///|
/// A PasswordMessage (cleartext or MD5 response).
pub fn encode_password(password : String) -> Bytes raise @Sql.SqlError {
  let body = @buffer.Buffer()
  write_cstring(body, password)
  frame(b'p', body)
}

///|
/// A SASLInitialResponse for `mechanism` with the client-first message.
pub fn encode_sasl_initial(
  mechanism : String,
  data : BytesView,
) -> Bytes raise @Sql.SqlError {
  let body = @buffer.Buffer()
  write_cstring(body, mechanism)
  body.write_int_be(data.length())
  body.write_bytesview(data)
  frame(b'p', body)
}

///|
/// A SASLResponse with the client-final message.
pub fn encode_sasl_response(data : BytesView) -> Bytes {
  let body = @buffer.Buffer()
  body.write_bytesview(data)
  frame(b'p', body)
}

///|
/// A simple-protocol Query.
pub fn encode_query(sql : String) -> Bytes raise @Sql.SqlError {
  let body = @buffer.Buffer()
  write_cstring(body, sql)
  frame(b'Q', body)
}

///|
/// A Parse of `sql` into the prepared statement `name` ("" for unnamed), with
/// parameter type OIDs (0 lets the server infer).
pub fn encode_parse(
  name : String,
  sql : String,
  param_types : ArrayView[Int32],
) -> Bytes raise @Sql.SqlError {
  let body = @buffer.Buffer()
  write_cstring(body, name)
  write_cstring(body, sql)
  write_count16(body, param_types.length())
  for t in param_types {
    body.write_int_be(t)
  }
  frame(b'P', body)
}

///|
/// A Bind of `statement` into `portal`: text-format parameters (None is NULL) and
/// per-column result formats (0 text, 1 binary).
pub fn encode_bind(
  portal : String,
  statement : String,
  params : ArrayView[Bytes?],
  result_formats : ArrayView[Int32],
) -> Bytes raise @Sql.SqlError {
  let body = @buffer.Buffer()
  write_cstring(body, portal)
  write_cstring(body, statement)
  write_int16(body, 0) // every parameter in text format
  write_count16(body, params.length())
  for p in params {
    match p {
      None => body.write_int_be(-1)
      Some(b) => {
        body.write_int_be(b.length())
        body.write_bytesview(b)
      }
    }
  }
  write_count16(body, result_formats.length())
  for f in result_formats {
    write_int16(body, f)
  }
  frame(b'B', body)
}

///|
/// A Describe of a prepared statement (`b'S'`) or portal (`b'P'`).
pub fn encode_describe(kind : Byte, name : String) -> Bytes raise @Sql.SqlError {
  let body = @buffer.Buffer()
  body.write_byte(kind)
  write_cstring(body, name)
  frame(b'D', body)
}

///|
/// An Execute of `portal` returning at most `max_rows` rows (0 = all).
pub fn encode_execute(
  portal : String,
  max_rows : Int32,
) -> Bytes raise @Sql.SqlError {
  let body = @buffer.Buffer()
  write_cstring(body, portal)
  body.write_int_be(max_rows)
  frame(b'E', body)
}

///|
/// A Close of a prepared statement (`b'S'`) or portal (`b'P'`).
pub fn encode_close(kind : Byte, name : String) -> Bytes raise @Sql.SqlError {
  let body = @buffer.Buffer()
  body.write_byte(kind)
  write_cstring(body, name)
  frame(b'C', body)
}

///|
/// A CopyFail aborting a COPY FROM STDIN with `message` (the server answers with an
/// ErrorResponse carrying it).
pub fn encode_copy_fail(message : String) -> Bytes raise @Sql.SqlError {
  let body = @buffer.Buffer()
  write_cstring(body, message)
  frame(b'f', body)
}

///|
/// A CopyData message carrying `data` (one chunk of COPY FROM STDIN input).
pub fn encode_copy_data(data : BytesView) -> Bytes {
  let out = @buffer.Buffer(capacity=data.length() + 5)
  out.write_byte(b'd')
  out.write_int_be(data.length() + 4)
  out.write_bytesview(data)
  out.to_bytes()
}

///|
/// The CopyDone message ending COPY FROM STDIN input.
pub fn encode_copy_done() -> Bytes {
  frame(b'c', @buffer.Buffer())
}

///|
/// The Sync message.
pub fn encode_sync() -> Bytes {
  frame(b'S', @buffer.Buffer())
}

///|
/// The Flush message.
pub fn encode_flush() -> Bytes {
  frame(b'H', @buffer.Buffer())
}

///|
/// The Terminate message.
pub fn encode_terminate() -> Bytes {
  frame(b'X', @buffer.Buffer())
}

///|
/// A column of a RowDescription.
#derive(Eq, @debug.Debug)
pub(all) struct FieldDescription {
  name : String
  table_oid : Int32
  column : Int32
  type_oid : Int32
  type_size : Int32
  type_modifier : Int32
  format : Int32
}

///|
/// A decoded backend message.
#derive(Eq, @debug.Debug)
pub(all) enum BackendMessage {
  AuthenticationOk
  AuthenticationCleartextPassword
  AuthenticationMd5Password(salt~ : Bytes)
  AuthenticationSasl(mechanisms~ : Array[String])
  AuthenticationSaslContinue(Bytes)
  AuthenticationSaslFinal(Bytes)
  AuthenticationUnsupported(Int32)
  BackendKeyData(process_id~ : Int32, secret_key~ : Bytes)
  ParameterStatus(name~ : String, value~ : String)
  ReadyForQuery(status~ : Byte)
  RowDescription(Array[FieldDescription])
  DataRow(Array[Bytes?])
  CommandComplete(tag~ : String)
  EmptyQueryResponse
  ErrorResponse(Array[(String, String)])
  NoticeResponse(Array[(String, String)])
  ParseComplete
  BindComplete
  CloseComplete
  NoData
  PortalSuspended
  ParameterDescription(Array[Int32])
  NotificationResponse(
    process_id~ : Int32,
    channel~ : String,
    payload~ : String,
  )
  /// The server is ready for COPY FROM STDIN data: the overall format (0 text, 1
  /// binary) and each column's format.
  CopyInResponse(format~ : Int32, columns~ : Array[Int32])
  /// The server is about to send COPY TO STDOUT data.
  CopyOutResponse(format~ : Int32, columns~ : Array[Int32])
  /// Bidirectional COPY (streaming replication); not supported by the driver.
  CopyBothResponse(format~ : Int32, columns~ : Array[Int32])
  CopyData(Bytes)
  CopyDone
  NegotiateProtocolVersion(minor~ : Int32, unsupported~ : Array[String])
}

///|
/// A cursor over one message body.
priv struct Cursor {
  data : Bytes
  mut pos : Int32
  end : Int32
}

///|
fn Cursor::need(self : Cursor, n : Int32) -> Unit raise @Sql.SqlError {
  if n < 0 || self.pos + n > self.end {
    raise protocol_error("truncated message")
  }
}

///|
fn Cursor::byte(self : Cursor) -> Byte raise @Sql.SqlError {
  self.need(1)
  let b = self.data[self.pos]
  self.pos += 1
  b
}

///|
fn Cursor::int16(self : Cursor) -> Int32 raise @Sql.SqlError {
  self.need(2)
  let v = (self.data[self.pos].to_int() << 8) | self.data[self.pos + 1].to_int()
  self.pos += 2
  // Sign-extend.
  if v >= 0x8000 {
    v - 0x10000
  } else {
    v
  }
}

///|
fn Cursor::int32(self : Cursor) -> Int32 raise @Sql.SqlError {
  self.need(4)
  let d = self.data
  let p = self.pos
  self.pos += 4
  (d[p].to_int() << 24) |
  (d[p + 1].to_int() << 16) |
  (d[p + 2].to_int() << 8) |
  d[p + 3].to_int()
}

///|
fn Cursor::bytes(self : Cursor, n : Int32) -> Bytes raise @Sql.SqlError {
  self.need(n)
  let out = self.data[self.pos:self.pos + n].to_owned()
  self.pos += n
  out
}

///|
fn Cursor::rest(self : Cursor) -> Bytes {
  let out = self.data[self.pos:self.end].to_owned()
  self.pos = self.end
  out
}

///|
fn Cursor::cstring(self : Cursor) -> String raise @Sql.SqlError {
  let start = self.pos
  while self.pos < self.end && self.data[self.pos] != 0 {
    self.pos += 1
  }
  if self.pos >= self.end {
    raise protocol_error("unterminated string")
  }
  let s = @utf8.decode_lossy(self.data[start:self.pos])
  self.pos += 1
  s
}

///|
fn Cursor::fields(self : Cursor) -> Array[(String, String)] raise @Sql.SqlError {
  let out : Array[(String, String)] = []
  while true {
    let code = self.byte()
    if code == 0 {
      break
    }
    let value = self.cstring()
    out.push((code.to_int().unsafe_to_char().to_string(), value))
  }
  out
}

///|
/// Decodes one message body for `tag`.
pub fn decode_message(
  tag : Byte,
  body : BytesView,
) -> BackendMessage raise @Sql.SqlError {
  let c : Cursor = { data: body.to_owned(), pos: 0, end: body.length(), }
  match tag {
    b'R' => {
      let code = c.int32()
      match code {
        0 => AuthenticationOk
        3 => AuthenticationCleartextPassword
        5 => AuthenticationMd5Password(salt=c.bytes(4))
        10 => {
          let mechanisms : Array[String] = []
          while c.pos < c.end {
            let m = c.cstring()
            if m == "" {
              break
            }
            mechanisms.push(m)
          }
          AuthenticationSasl(mechanisms~)
        }
        11 => AuthenticationSaslContinue(c.rest())
        12 => AuthenticationSaslFinal(c.rest())
        other => AuthenticationUnsupported(other)
      }
    }
    b'K' => {
      let process_id = c.int32()
      let key = c.rest()
      if key.length() < 4 || key.length() > 256 {
        raise protocol_error("invalid BackendKeyData")
      }
      BackendKeyData(process_id~, secret_key=key)
    }
    b'S' => {
      let name = c.cstring()
      ParameterStatus(name~, value=c.cstring())
    }
    b'Z' => ReadyForQuery(status=c.byte())
    b'T' => {
      let n = c.int16()
      if n < 0 {
        raise protocol_error("negative field count")
      }
      let fields : Array[FieldDescription] = []
      for _ in 0..<n {
        let name = c.cstring()
        let table_oid = c.int32()
        let column = c.int16()
        let type_oid = c.int32()
        let type_size = c.int16()
        let type_modifier = c.int32()
        let format = c.int16()
        fields.push({
          name,
          table_oid,
          column,
          type_oid,
          type_size,
          type_modifier,
          format,
        })
      }
      RowDescription(fields)
    }
    b'D' => {
      let n = c.int16()
      if n < 0 {
        raise protocol_error("negative column count")
      }
      let values : Array[Bytes?] = []
      for _ in 0..<n {
        let len = c.int32()
        if len == -1 {
          values.push(None)
        } else if len < 0 {
          raise protocol_error("negative value length")
        } else {
          values.push(Some(c.bytes(len)))
        }
      }
      DataRow(values)
    }
    b'C' => CommandComplete(tag=c.cstring())
    b'I' => EmptyQueryResponse
    b'E' => ErrorResponse(c.fields())
    b'N' => NoticeResponse(c.fields())
    b'1' => ParseComplete
    b'2' => BindComplete
    b'3' => CloseComplete
    b'n' => NoData
    b's' => PortalSuspended
    b't' => {
      let n = c.int16()
      let oids : Array[Int32] = []
      for _ in 0..<n {
        oids.push(c.int32())
      }
      ParameterDescription(oids)
    }
    b'A' => {
      let process_id = c.int32()
      let channel = c.cstring()
      NotificationResponse(process_id~, channel~, payload=c.cstring())
    }
    b'G' | b'H' | b'W' => {
      let format = c.byte().to_int()
      let n = c.int16()
      if n < 0 {
        raise protocol_error("negative COPY column count")
      }
      let columns : Array[Int32] = []
      for _ in 0..<n {
        columns.push(c.int16())
      }
      match tag {
        b'G' => CopyInResponse(format~, columns~)
        b'H' => CopyOutResponse(format~, columns~)
        _ => CopyBothResponse(format~, columns~)
      }
    }
    b'd' => CopyData(c.rest())
    b'c' => CopyDone
    b'v' => {
      let minor = c.int32()
      let n = c.int32()
      let unsupported : Array[String] = []
      for _ in 0..<n {
        unsupported.push(c.cstring())
      }
      NegotiateProtocolVersion(minor~, unsupported~)
    }
    _ =>
      raise protocol_error(
        "unknown message type 0x" + tag.to_int().to_string(radix=16),
      )
  }
}

///|
/// Incremental framing of the backend byte stream: ¤feed¤ received bytes, then take
/// complete messages with ¤next¤. Buffering is amortized linear (consumed bytes are
/// compacted away lazily). A message whose declared length exceeds
/// ¤max_message_size¤ is a protocol error, so a hostile or confused server cannot make
/// the client buffer without bound.
pub struct MessageReader {
  priv mut buf : @buffer.Buffer
  priv mut pos : Int32
  priv max_message_size : Int32
}

///|
/// A reader accepting messages up to ¤max_message_size¤ bytes (default 16 MiB).
pub fn MessageReader::new(
  max_message_size~ : Int32 = 16 * 1024 * 1024,
) -> MessageReader {
  { buf: @buffer.Buffer(), pos: 0, max_message_size, }
}

///|
/// Appends received bytes.
pub fn MessageReader::feed(self : MessageReader, chunk : BytesView) -> Unit {
  if self.pos > 0 && self.pos * 2 >= self.buf.length() {
    let tail = Bytes::from_array(self.buf.view()[self.pos:])
    let fresh = @buffer.Buffer(capacity=tail.length() + chunk.length())
    fresh.write_bytesview(tail)
    self.buf = fresh
    self.pos = 0
  }
  self.buf.write_bytesview(chunk)
}

///|
/// The number of buffered, unconsumed bytes.
pub fn MessageReader::buffered(self : MessageReader) -> Int32 {
  self.buf.length() - self.pos
}

///|
/// The next complete message, or None when more bytes are needed.
pub fn MessageReader::next(
  self : MessageReader,
) -> BackendMessage? raise @Sql.SqlError {
  let d = self.buf.view()
  let p = self.pos
  let avail = d.length() - p
  if avail < 5 {
    return None
  }
  let tag = d[p]
  let len = (d[p + 1].to_int() << 24) |
    (d[p + 2].to_int() << 16) |
    (d[p + 3].to_int() << 8) |
    d[p + 4].to_int()
  if len < 4 {
    raise protocol_error("invalid message length")
  }
  if len > self.max_message_size {
    raise @Sql.SqlError::connection(
      "PostgreSQL message of \{len} bytes exceeds max_message_size \{self.max_message_size}",
      operation="protocol",
    )
  }
  if avail < len + 1 {
    return None
  }
  let body = Bytes::from_array(d[p + 5:p + 1 + len])
  let msg = decode_message(tag, body)
  self.pos = p + 1 + len
  if self.pos == self.buf.length() {
    self.buf.reset()
    self.pos = 0
  }
  Some(msg)
}
