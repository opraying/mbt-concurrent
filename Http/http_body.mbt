/// - **Overlay**: raii-async — Buffered and streamed HTTP message body representation (Effect HttpBody).

///|
/// Failure to encode or read an HTTP body.
#derive(Eq, @debug.Debug)
pub(all) suberror HttpBodyError {
  /// The body is not valid JSON (or could not be encoded as JSON).
  JsonError(String)
  /// The body is not valid UTF-8 text or url-encoded data.
  DecodeError(String)
  /// The underlying byte stream failed.
  StreamError(String)
  /// The body is larger than the receiver accepts (the limit in bytes), e.g.
  /// a chunked request body past `HttpServerOptions.max_body_size`.
  TooLarge(Int64)
}

///|
/// Body of a request or response (Effect HttpBody).
pub(all) enum HttpBody {
  /// No body.
  Empty
  /// A fully buffered body.
  BytesBody(Bytes, content_type~ : String)
  /// A streamed body; content_length is sent when known, otherwise the
  /// transport uses chunked transfer encoding.
  StreamBody(
    @Stream.Stream[Bytes, HttpBodyError],
    content_type~ : String,
    content_length~ : Int64?,
  )
}

///|
/// The empty body.
pub fn HttpBody::empty() -> HttpBody {
  Empty
}

///|
/// A buffered binary body (default content type application/octet-stream).
#alias(bytes)
pub fn HttpBody::uint8_array(
  body : Bytes,
  content_type~ : String = "application/octet-stream",
) -> HttpBody {
  BytesBody(body, content_type~)
}

///|
/// A UTF-8 text body (default content type text/plain).
pub fn HttpBody::text(
  body : String,
  content_type~ : String = "text/plain",
) -> HttpBody {
  BytesBody(@utf8.encode(body), content_type~)
}

///|
/// A JSON body (content type application/json). Encoding cannot fail.
#alias(json_unsafe)
pub fn HttpBody::json(body : Json) -> HttpBody {
  BytesBody(@utf8.encode(body.stringify()), content_type="application/json")
}

///|
/// Encode `body` using `schema` to JSON and build a buffered JSON `HttpBody`
/// (Effect `HttpBody.jsonSchema`). Raises `HttpBodyError::JsonError` if schema
/// encoding fails.
pub fn[A] HttpBody::json_schema(
  schema : @Schema.Schema[A],
  body : A,
  content_type~ : String = "application/json",
  errors~ : @Schema.Errors = All,
) -> HttpBody raise HttpBodyError {
  match schema.encode_result(body, errors~) {
    Ok(json) => BytesBody(@utf8.encode(json.stringify()), content_type~)
    Err(issue) => raise JsonError(issue.format())
  }
}

///|
/// Create a raw `HttpBody` from pre-encoded bytes with optional `content_type`
/// (default `"application/octet-stream"`) and `content_length` metadata
/// (Effect `HttpBody.raw`).
pub fn HttpBody::raw(
  body : Bytes,
  content_type~ : String = "application/octet-stream",
  content_length? : Int64,
) -> HttpBody {
  match content_length {
    Some(len) if len != body.length().to_int64() =>
      StreamBody(
        @Stream.Stream::succeed(body),
        content_type~,
        content_length=Some(len),
      )
    _ => BytesBody(body, content_type~)
  }
}

///|
/// An application/x-www-form-urlencoded body.
pub fn HttpBody::url_params(params : UrlParams) -> HttpBody {
  BytesBody(
    @utf8.encode(UrlParams::to_string(params)),
    content_type="application/x-www-form-urlencoded",
  )
}

///|
/// A streamed body (default content type application/octet-stream).
pub fn HttpBody::stream(
  body : @Stream.Stream[Bytes, HttpBodyError],
  content_type~ : String = "application/octet-stream",
  content_length? : Int64,
) -> HttpBody {
  StreamBody(body, content_type~, content_length~)
}

///|
/// A `multipart/form-data` body encoded from `FormData` (Effect HttpBody.formData).
pub fn HttpBody::form_data(form : FormData, boundary? : String) -> HttpBody {
  let (content_type, bytes) = form.encode(boundary?)
  BytesBody(bytes, content_type~)
}

///|
/// A `multipart/form-data` body built from key/value string pairs
/// (Effect HttpBody.formDataRecord).
pub fn HttpBody::form_data_record(
  entries : ArrayView[(String, String)],
  boundary? : String,
) -> HttpBody {
  let mut form = FormData::empty()
  for entry in entries {
    form = form.append_field(entry.0, entry.1)
  }
  HttpBody::form_data(form, boundary?)
}

///|
/// Stream a file from `fs` using already-fetched metadata
/// (Effect HttpBody.fileFromInfo).
pub fn HttpBody::file_from_info(
  fs : @Platform.FileSystem,
  path : String,
  info : @Platform.FileInfo,
  content_type? : String,
  chunk_size? : Int32,
) -> HttpBody {
  let ct = match content_type {
    Some(c) => c
    None => Mime::get_type(path).unwrap_or("application/octet-stream")
  }
  let stream = fs
    .stream(path, chunk_size?)
    .map_error(err => StreamError(err.to_string()))
  StreamBody(stream, content_type=ct, content_length=Some(info.size))
}

///|
/// Stat `path` on `fs` and return a streamed file body (Effect HttpBody.file).
pub async fn HttpBody::file(
  fs : @Platform.FileSystem,
  path : String,
  content_type? : String,
  chunk_size? : Int32,
) -> @Concurrent.Outcome[HttpBody, @Platform.PlatformError] noraise {
  fs
  .stat(path)
  .map(info => {
    HttpBody::file_from_info(fs, path, info, content_type?, chunk_size?)
  })
}

///|
/// Whether this is the empty body.
pub fn HttpBody::is_empty(self : HttpBody) -> Bool {
  self is Empty
}

///|
/// Content type of the body, if it has one.
pub fn HttpBody::content_type(self : HttpBody) -> String? {
  match self {
    Empty => None
    BytesBody(_, content_type~) => Some(content_type)
    StreamBody(_, content_type~, ..) => Some(content_type)
  }
}

///|
/// Length in bytes when it is known up front.
pub fn HttpBody::content_length(self : HttpBody) -> Int64? {
  match self {
    Empty => None
    BytesBody(bytes, ..) => Some(bytes.length().to_int64())
    StreamBody(_, content_length~, ..) => content_length
  }
}

///|
/// The body as a byte stream (a single chunk for buffered bodies).
pub fn HttpBody::to_stream(
  self : HttpBody,
) -> @Stream.Stream[Bytes, HttpBodyError] {
  match self {
    Empty => @Stream.Stream::empty()
    BytesBody(bytes, ..) => @Stream.Stream::succeed(bytes)
    StreamBody(stream, ..) => stream
  }
}

///|
fn concat_bytes(chunks : Array[Bytes]) -> Bytes {
  if chunks.length() == 1 {
    return chunks[0]
  }
  let out : Array[Byte] = []
  for chunk in chunks {
    for b in chunk {
      out.push(b)
    }
  }
  Bytes::from_array(out[:])
}

///|
/// Collect the whole body in memory. Streamed bodies are consumed.
pub async fn HttpBody::to_bytes(
  self : HttpBody,
) -> @Concurrent.Outcome[Bytes, HttpBodyError] noraise {
  match self {
    Empty => Success(b"")
    BytesBody(bytes, ..) => Success(bytes)
    StreamBody(stream, ..) => stream.run_collect().map(concat_bytes)
  }
}

///|
pub impl Show for HttpBody with fn output(self, logger) {
  match self {
    Empty => logger.write_string("Empty")
    BytesBody(bytes, content_type~) =>
      logger.write_string("BytesBody(\{bytes.length()} bytes, \{content_type})")
    StreamBody(_, content_type~, ..) =>
      logger.write_string("StreamBody(\{content_type})")
  }
}

///|
/// Shared, cacheable body of an incoming message (client response or server
/// request). Streamed bodies are collected at most once; a failed collection
/// is remembered so later reads report the same failure instead of an empty
/// body.
priv struct BodyCell {
  mut buffered : Bytes?
  mut stream : @Stream.Stream[Bytes, HttpBodyError]?
  mut failed : @Concurrent.Outcome[Bytes, HttpBodyError]?
}

///|
fn BodyCell::from_body(body : HttpBody) -> BodyCell {
  match body {
    Empty => { buffered: Some(b""), stream: None, failed: None, }
    BytesBody(bytes, ..) =>
      { buffered: Some(bytes), stream: None, failed: None, }
    StreamBody(stream, ..) =>
      { buffered: None, stream: Some(stream), failed: None, }
  }
}

///|
async fn BodyCell::bytes(
  self : BodyCell,
) -> @Concurrent.Outcome[Bytes, HttpBodyError] noraise {
  if self.buffered is Some(bytes) {
    return Success(bytes)
  }
  if self.failed is Some(out) {
    return out
  }
  guard self.stream is Some(stream) else {
    return Failure(StreamError("body stream was already consumed"))
  }
  self.stream = None
  let out = stream.run_collect().map(concat_bytes)
  if out is Success(bytes) {
    self.buffered = Some(bytes)
  } else {
    self.failed = Some(out)
  }
  out
}

///|
fn BodyCell::to_stream(self : BodyCell) -> @Stream.Stream[Bytes, HttpBodyError] {
  if self.buffered is Some(bytes) {
    return if bytes.length() == 0 {
      @Stream.Stream::empty()
    } else {
      @Stream.Stream::succeed(bytes)
    }
  }
  match self.stream {
    Some(stream) => {
      self.stream = None
      stream
    }
    None =>
      @Stream.Stream::fail(StreamError("body stream was already consumed"))
  }
}

///|
fn BodyCell::to_body(self : BodyCell, content_type : String) -> HttpBody {
  if self.buffered is Some(bytes) {
    return if bytes.length() == 0 {
      Empty
    } else {
      BytesBody(bytes, content_type~)
    }
  }
  StreamBody(self.to_stream(), content_type~, content_length=None)
}

///|
fn decode_text(bytes : Bytes) -> String raise HttpBodyError {
  @utf8.decode(bytes) catch {
    _ => raise DecodeError("body is not valid UTF-8")
  }
}

///|
fn decode_json(bytes : Bytes) -> Json raise HttpBodyError {
  let text = decode_text(bytes)
  @json.parse(text) catch {
    err => raise JsonError(@debug.to_string(err))
  }
}
