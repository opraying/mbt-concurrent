/// - **Overlay**: raii-async — High-level multipart/form-data builder, streaming parser, filesystem persistence, and Schema codecs (Effect Multipart).

///|
/// Reason a multipart operation failed (Effect Multipart.MultipartErrorReason).
#derive(Eq, @debug.Debug)
pub(all) enum MultipartErrorReason {
  FileTooLarge
  FieldTooLarge
  BodyTooLarge
  TooManyParts
  InternalError
  Parse
}

///|
fn multipart_reason_status(reason : MultipartErrorReason) -> Int32 {
  match reason {
    FileTooLarge | FieldTooLarge | BodyTooLarge | TooManyParts => 413
    InternalError => 500
    Parse => 400
  }
}

///|
/// Error raised while parsing, streaming, or persisting `multipart/form-data`
/// bodies (Effect Multipart.MultipartError).
#derive(Eq, @debug.Debug)
pub(all) suberror MultipartError {
  MultipartError(reason~ : MultipartErrorReason, message~ : String)
}

///|
/// Convert a `MultipartError` into its standard HTTP response (400 for Parse,
/// 413 for size/count limits, 500 for InternalError).
pub fn MultipartError::to_response(self : MultipartError) -> HttpServerResponse {
  match self {
    MultipartError(reason~, ..) =>
      HttpServerResponse::empty(status=multipart_reason_status(reason))
  }
}

///|
pub impl Show for MultipartError with fn output(self, logger) {
  match self {
    MultipartError(reason~, message~) =>
      logger.write_string(
        "MultipartError(\{@debug.to_string(reason)}): \{message}",
      )
  }
}

///|
pub impl Respondable for MultipartError with fn to_http_response(self) {
  self.to_response()
}

///|
fn convert_parse_error(err : MultipartParseError) -> MultipartError {
  match err {
    ReachedLimit(MaxParts) =>
      MultipartError(
        reason=TooManyParts,
        message="multipart max_parts exceeded",
      )
    ReachedLimit(MaxFieldSize) =>
      MultipartError(
        reason=FieldTooLarge,
        message="multipart max_field_size exceeded",
      )
    ReachedLimit(MaxPartSize) =>
      MultipartError(
        reason=FileTooLarge,
        message="multipart max_part_size exceeded",
      )
    ReachedLimit(MaxTotalSize) =>
      MultipartError(
        reason=BodyTooLarge,
        message="multipart max_total_size exceeded",
      )
    other => MultipartError(reason=Parse, message=Show::to_string(other))
  }
}

///|
/// A decoded text form field from a multipart body (Effect Multipart.Field).
#derive(Eq, @debug.Debug)
pub(all) struct FieldPart {
  key : String
  content_type : String
  value : String
}

///|
/// A streamed uploaded file part from a multipart body (Effect Multipart.File).
pub struct FilePart {
  key : String
  name : String
  content_type : String
  content : @Stream.Stream[Bytes, MultipartError]
}

///|
/// Collect the entire file part content into memory as `Bytes`.
pub async fn FilePart::bytes(
  self : FilePart,
) -> @Concurrent.Outcome[Bytes, MultipartError] noraise {
  Multipart::collect_uint8_array(self.content)
}

///|
/// A multipart file part persisted to the filesystem (Effect Multipart.PersistedFile).
#derive(Eq, @debug.Debug)
pub(all) struct PersistedFile {
  key : String
  name : String
  content_type : String
  path : String
}

///|
/// A parsed multipart part: either a text `Field` or a streamed `File`
/// (Effect Multipart.Part).
pub(all) enum Part {
  Field(FieldPart)
  File(FilePart)
}

///|
/// A persisted entry in a `Persisted` multipart record.
#derive(Eq, @debug.Debug)
pub(all) enum PersistedValue {
  Text(String)
  Texts(Array[String])
  Files(Array[PersistedFile])
  /// Files followed by text fields under the same key, in arrival order
  /// (Effect keeps them in one array).
  Mixed(Array[PersistedEntry])
}

///|
/// One element of a mixed persisted array: a text field or a persisted file.
#derive(Eq, @debug.Debug)
pub(all) enum PersistedEntry {
  EntryText(String)
  EntryFile(PersistedFile)
}

///|
/// Persisted representation of a parsed multipart request where uploaded files
/// have been written to a scoped temporary directory (Effect Multipart.Persisted).
#derive(Eq, @debug.Debug)
pub struct Persisted {
  entries : Map[String, PersistedValue]
}

///|
/// Look up a single text field value by key.
pub fn Persisted::get_field(self : Persisted, key : String) -> String? {
  match self.entries.get(key) {
    Some(Text(v)) => Some(v)
    Some(Texts(vs)) if !vs.is_empty() => Some(vs[0])
    Some(Mixed(xs)) =>
      xs.fold(init=None, fn(acc, x) {
        match (acc, x) {
          (None, EntryText(v)) => Some(v)
          _ => acc
        }
      })
    _ => None
  }
}

///|
/// Look up all text values stored under key.
pub fn Persisted::get_fields(self : Persisted, key : String) -> Array[String] {
  match self.entries.get(key) {
    Some(Text(v)) => [v]
    Some(Texts(vs)) => vs.copy()
    Some(Mixed(xs)) =>
      xs.filter_map(x => {
        match x {
          EntryText(v) => Some(v)
          EntryFile(_) => None
        }
      })
    _ => []
  }
}

///|
/// Look up all persisted files stored under key.
pub fn Persisted::get_files(
  self : Persisted,
  key : String,
) -> Array[PersistedFile] {
  match self.entries.get(key) {
    Some(Files(fs)) => fs.copy()
    Some(Mixed(xs)) =>
      xs.filter_map(x => {
        match x {
          EntryFile(f) => Some(f)
          EntryText(_) => None
        }
      })
    _ => []
  }
}

///|
fn persisted_file_to_json(file : PersistedFile) -> Json {
  let obj : Map[String, Json] = Map([])
  obj["key"] = Json::string(file.key)
  obj["name"] = Json::string(file.name)
  obj["contentType"] = Json::string(file.content_type)
  obj["path"] = Json::string(file.path)
  Json::object(obj)
}

///|
/// Convert persisted multipart data to a JSON object suitable for `@Schema`
/// decoding.
pub fn Persisted::to_json(self : Persisted) -> Json {
  let obj : Map[String, Json] = Map([])
  for k, v in self.entries {
    match v {
      Text(s) => obj[k] = Json::string(s)
      Texts(xs) => obj[k] = Json::array(xs.map(s => Json::string(s)))
      Files(fs) => obj[k] = Json::array(fs.map(persisted_file_to_json))
      Mixed(xs) =>
        obj[k] = Json::array(
          xs.map(x => {
            match x {
              EntryText(v) => Json::string(v)
              EntryFile(f) => persisted_file_to_json(f)
            }
          }),
        )
    }
  }
  Json::object(obj)
}

///|
/// Limits and MIME overrides applied when parsing multipart requests.
#derive(Eq, @debug.Debug)
pub(all) struct MultipartLimits {
  max_parts : Int32?
  max_field_size : Int64?
  max_file_size : Int64?
  max_total_size : Int64?
  field_mime_types : Array[String]
}

///|
/// Build `MultipartLimits` with optional constraints.
pub fn MultipartLimits::new(
  max_parts? : Int32,
  max_field_size? : Int64,
  max_file_size? : Int64,
  max_total_size? : Int64,
  field_mime_types? : ArrayView[String],
) -> MultipartLimits {
  {
    max_parts,
    max_field_size,
    max_file_size,
    max_total_size,
    field_mime_types: match field_mime_types {
      Some(xs) => xs.to_owned()
      // Effect's default treats `application/json` parts as fields.
      None => ["application/json"]
    },
  }
}

///|
let multipart_limits_tag : @Layer.ServiceTag[MultipartLimits] = @Layer.ServiceTag::new(
  "opraying/concurrent/Http/MultipartLimits",
)

///|
/// Service tag under which `MultipartLimits` is registered in a `@Layer.Context`.
pub fn MultipartLimits::tag() -> @Layer.ServiceTag[MultipartLimits] {
  multipart_limits_tag
}

///|
/// An entry in an outgoing `multipart/form-data` payload.
#derive(Eq, @debug.Debug)
pub(all) enum FormDataEntry {
  /// Plain text form field.
  TextField(name~ : String, value~ : String, content_type~ : String?)
  /// Binary/file upload field.
  FileField(
    name~ : String,
    filename~ : String,
    content_type~ : String,
    data~ : Bytes,
  )
}

///|
/// Builder for RFC 7578 `multipart/form-data` request and response bodies.
#derive(Eq, @debug.Debug)
pub struct FormData {
  entries : Array[FormDataEntry]
}

///|
/// An empty `FormData` payload.
pub fn FormData::empty() -> FormData {
  { entries: [], }
}

///|
/// Append a text form field to this `FormData`.
pub fn FormData::append_field(
  self : FormData,
  name : String,
  value : String,
  content_type? : String,
) -> FormData {
  let entries = self.entries.copy()
  entries.push(TextField(name~, value~, content_type~))
  { entries, }
}

///|
/// Append a file upload entry to this `FormData`.
pub fn FormData::append_file(
  self : FormData,
  name : String,
  filename : String,
  data : Bytes,
  content_type? : String,
) -> FormData {
  let ct = match content_type {
    Some(c) => c
    None => Mime::get_type(filename).unwrap_or("application/octet-stream")
  }
  let entries = self.entries.copy()
  entries.push(FileField(name~, filename~, content_type=ct, data~))
  { entries, }
}

///|
fn escape_quoted_param(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    match c {
      '"' => sb.write_string("%22")
      '\r' => sb.write_string("%0D")
      '\n' => sb.write_string("%0A")
      _ => sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// Encode this `FormData` as RFC 7578 `multipart/form-data`, returning
/// `(content_type_header, body_bytes)`.
pub fn FormData::encode(
  self : FormData,
  boundary~ : String = "----mbtConcurrentBoundary7MA4YWxkTrZu0gW",
) -> (String, Bytes) {
  let out : Array[Byte] = []
  let push_str = (s : String) => {
    for b in @utf8.encode(s) {
      out.push(b)
    }
  }
  for entry in self.entries {
    push_str("--\{boundary}\r\n")
    match entry {
      TextField(name~, value~, content_type~) => {
        push_str(
          "Content-Disposition: form-data; name=\"\{escape_quoted_param(name)}\"\r\n",
        )
        if content_type is Some(ct) {
          push_str("Content-Type: \{ct}\r\n")
        }
        push_str("\r\n")
        push_str(value)
        push_str("\r\n")
      }
      FileField(name~, filename~, content_type~, data~) => {
        push_str(
          "Content-Disposition: form-data; name=\"\{escape_quoted_param(name)}\"; filename=\"\{escape_quoted_param(filename)}\"\r\n",
        )
        push_str("Content-Type: \{content_type}\r\n\r\n")
        for b in data {
          out.push(b)
        }
        push_str("\r\n")
      }
    }
  }
  push_str("--\{boundary}--\r\n")
  ("multipart/form-data; boundary=\{boundary}", Bytes::from_array(out[:]))
}

///|
/// Namespace for high-level multipart parsing, persistence, and Schema helpers
/// (Effect Multipart).
pub(all) struct Multipart {}

///|
/// Build a `MultipartParserConfig` from request headers and optional limits
/// (Effect Multipart.makeConfig).
pub fn Multipart::make_config(
  headers : Headers,
  limits? : MultipartLimits,
) -> MultipartParserConfig {
  match limits {
    None => Multipart::make_config(headers, limits=MultipartLimits::new())
    Some(l) => {
      let field_mimes = l.field_mime_types.copy()
      let is_file : ((PartInfo) -> Bool)? = if field_mimes.is_empty() {
        None
      } else {
        Some(info => {
          let forced_field = field_mimes
            .iter()
            .any(m => info.content_type.contains(m))
          !forced_field && MultipartParser::default_is_file(info)
        })
      }
      {
        headers,
        is_file,
        max_parts: l.max_parts,
        max_total_size: l.max_total_size,
        max_part_size: l.max_file_size,
        max_field_size: l.max_field_size,
      }
    }
  }
}

///|
priv struct FileChunkQueue {
  chunks : Array[Bytes]
  mut finished : Bool
}

///|
/// Create a `@Stream.Channel` that transforms raw request body byte chunks into
/// parsed `Part` values (Effect Multipart.makeChannel).
pub fn Multipart::make_channel(
  headers : Headers,
  limits? : MultipartLimits,
) -> @Stream.Channel[Part, Bytes, MultipartError, MultipartError, Unit, Unit] {
  let config = Multipart::make_config(headers, limits?)
  @Stream.Channel::from_pull(fn(_scope, _tg, upstream) {
    let parts_buf : Array[Part] = []
    let parse_err : Ref[MultipartError?] = { val: None, }
    let upstream_halt : Ref[@Concurrent.Cause[MultipartError]?] = { val: None, }
    let done : Ref[Bool] = { val: false, }
    let ended : Ref[Bool] = { val: false, }
    let parser_ref : Ref[MultipartParser?] = { val: None, }
    async fn pump_one() -> Bool noraise {
      if done.val || parse_err.val is Some(_) || upstream_halt.val is Some(_) {
        return false
      }
      match upstream.next() {
        Emit(chunks) => {
          if parser_ref.val is Some(p) {
            for c in chunks {
              p.write(c[:])
              if done.val || parse_err.val is Some(_) {
                break
              }
            }
          }
          true
        }
        Done(_) => {
          if !ended.val {
            ended.val = true
            if parser_ref.val is Some(p) {
              p.end()
            }
          }
          false
        }
        Halt(cause) => {
          upstream_halt.val = Some(cause)
          false
        }
      }
    }
    let parser = MultipartParser::make(
      headers=config.headers,
      is_file?=config.is_file,
      max_parts?=config.max_parts,
      max_total_size?=config.max_total_size,
      max_part_size?=config.max_part_size,
      max_field_size=config.max_field_size.unwrap_or(10485760L),
      on_field=(info, bytes) => {
        let value = MultipartParser::decode_field(info, bytes[:])
        parts_buf.push(
          Field({ key: info.name, content_type: info.content_type, value, }),
        )
      },
      on_file=info => {
        let queue : FileChunkQueue = { chunks: [], finished: false, }
        let file_stream : @Stream.Stream[Bytes, MultipartError] = @Stream.Stream::from_pull(fn(
            _s,
            _t,
          ) {
            @Stream.Pull::new(async fn() {
              while queue.chunks.is_empty() {
                if queue.finished {
                  return @Stream.PullStep::End
                }
                if parse_err.val is Some(err) {
                  return @Stream.PullStep::Halt(@Concurrent.Cause::fail(err))
                }
                if upstream_halt.val is Some(cause) {
                  return @Stream.PullStep::Halt(cause)
                }
                if !pump_one() && queue.chunks.is_empty() {
                  if parse_err.val is Some(err) {
                    return @Stream.PullStep::Halt(@Concurrent.Cause::fail(err))
                  }
                  if upstream_halt.val is Some(cause) {
                    return @Stream.PullStep::Halt(cause)
                  }
                  return @Stream.PullStep::End
                }
              }
              let out = queue.chunks.copy()
              queue.chunks.clear()
              @Stream.PullStep::Emit(out)
            })
          },
        )
        parts_buf.push(
          File({
            key: info.name,
            name: info.filename.unwrap_or(info.name),
            content_type: info.content_type,
            content: file_stream,
          }),
        )
        chunk => {
          match chunk {
            Some(bytes) => queue.chunks.push(bytes)
            None => queue.finished = true
          }
        }
      },
      on_error=err => parse_err.val = Some(convert_parse_error(err)),
      on_done=() => done.val = true,
    )
    parser_ref.val = Some(parser)
    async fn() -> @Stream.ChannelStep[Part, MultipartError, Unit] noraise {
      while parts_buf.is_empty() {
        if parse_err.val is Some(err) {
          return @Stream.ChannelStep::Halt(@Concurrent.Cause::fail(err))
        }
        if upstream_halt.val is Some(cause) {
          return @Stream.ChannelStep::Halt(cause)
        }
        if done.val {
          return @Stream.ChannelStep::Done(())
        }
        if !pump_one() && parts_buf.is_empty() {
          if parse_err.val is Some(err) {
            return @Stream.ChannelStep::Halt(@Concurrent.Cause::fail(err))
          }
          if upstream_halt.val is Some(cause) {
            return @Stream.ChannelStep::Halt(cause)
          }
          return @Stream.ChannelStep::Done(())
        }
      }
      let out = parts_buf.copy()
      parts_buf.clear()
      @Stream.ChannelStep::Emit(out)
    }
  })
}

///|
/// Parse a byte stream into a stream of `Part` values using `headers` and
/// optional `limits`.
pub fn Multipart::stream(
  headers : Headers,
  body : @Stream.Stream[Bytes, HttpBodyError],
  limits? : MultipartLimits,
) -> @Stream.Stream[Part, MultipartError] {
  body
  .map_error(err => MultipartError(reason=Parse, message=@debug.to_string(err)))
  .pipe_through_channel(Multipart::make_channel(headers, limits?))
}

///|
/// Collect a byte stream into a single `Bytes` buffer, optionally enforcing
/// `max_size` (failing with `FileTooLarge` when exceeded)
/// (Effect Multipart.collectUint8Array).
pub async fn Multipart::collect_uint8_array(
  stream : @Stream.Stream[Bytes, MultipartError],
  max_size? : Int64,
) -> @Concurrent.Outcome[Bytes, MultipartError] noraise {
  let limited = match max_size {
    Some(limit) =>
      stream.limit_bytes(limit, () => {
        @Stream.Stream::fail(
          MultipartError(
            reason=FileTooLarge,
            message="file exceeds max size \{limit}",
          ),
        )
      })
    None => stream
  }
  limited.run_collect().map(concat_bytes)
}

///|
fn utf8_char_len(c : Char) -> Int32 {
  let n = c.to_int()
  if n < 0x80 {
    1
  } else if n < 0x800 {
    2
  } else if n < 0x10000 {
    3
  } else {
    4
  }
}

///|
/// The name a persisted file is stored under: the basename of the uploaded
/// filename, keeping its trailing 128 UTF-8 bytes without splitting code
/// points, falling back to "file" for empty and dot names (Effect
/// Multipart.toPersisted).
fn persisted_file_name(base : String) -> String {
  let chars = base.to_array()
  let mut bytes = 0
  let mut start = chars.length()
  while start > 0 {
    let n = utf8_char_len(chars[start - 1])
    if bytes + n > 128 {
      break
    }
    bytes = bytes + n
    start = start - 1
  }
  let name = String::from_array(chars[start:])
  if name == "" || name == "." || name == ".." {
    "file"
  } else {
    name
  }
}

///|
/// Persist all parts from a multipart stream, writing uploaded files into a
/// scoped temporary directory on `fs` (automatically cleaned up when `scope`
/// closes) and returning the `Persisted` record (Effect Multipart.toPersisted).
pub async fn Multipart::to_persisted(
  parts : @Stream.Stream[Part, MultipartError],
  fs : @Platform.FileSystem,
  scope : @Async.AsyncScope,
  path_service? : @Platform.Path,
  directory? : String,
) -> @Concurrent.Outcome[Persisted, MultipartError] noraise {
  let path_svc = path_service.unwrap_or(@Platform.Path::posix())
  let temp_dir : Ref[String?] = { val: None, }
  let file_index : Ref[Int32] = { val: 0, }
  let used_paths : Array[String] = []
  let entries : Map[String, PersistedValue] = Map([])
  let res = parts.run_for_each(async fn(part) {
    match part {
      Field(field) => {
        match entries.get(field.key) {
          None => entries[field.key] = Text(field.value)
          Some(Text(prev)) => entries[field.key] = Texts([prev, field.value])
          Some(Texts(arr)) => arr.push(field.value)
          Some(Files(fs)) =>
            entries[field.key] = Mixed(
              {
                let xs : Array[PersistedEntry] = fs.map(f => EntryFile(f))
                xs.push(EntryText(field.value))
                xs
              },
            )
          Some(Mixed(xs)) => xs.push(EntryText(field.value))
        }
        Success(())
      }
      // File parts with an empty filename are skipped, as Effect does.
      File(file) if file.name == "" => Success(())
      File(file) => {
        let dir = match temp_dir.val {
          Some(d) => d
          None =>
            match
              fs.make_temp_directory_scoped(
                scope,
                directory?,
                prefix="multipart-",
              ) {
              Success(d) => {
                temp_dir.val = Some(d)
                d
              }
              Failure(err) =>
                return Failure(
                  MultipartError(reason=InternalError, message=err.to_string()),
                )
              FailureWithCleanup(err, c) =>
                return FailureWithCleanup(
                  MultipartError(reason=InternalError, message=err.to_string()),
                  c,
                )
              Interrupted(r) => return Interrupted(r)
              InterruptedWithCleanup(r, c) =>
                return InterruptedWithCleanup(r, c)
              Defect(d) => return Defect(d)
            }
        }
        // Store under the basename; only a collision adds an index prefix.
        let file_name = persisted_file_name(path_svc.basename(file.name))
        let mut target = path_svc.join([dir, file_name])
        while used_paths.contains(target) {
          let idx = file_index.val
          file_index.val = idx + 1
          target = path_svc.join([dir, "\{idx}-\{file_name}"])
        }
        used_paths.push(target)
        let bytes = match Multipart::collect_uint8_array(file.content) {
          Success(b) => b
          Failure(err) => return Failure(err)
          FailureWithCleanup(err, c) => return FailureWithCleanup(err, c)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
          Defect(d) => return Defect(d)
        }
        match fs.write_file(target, bytes[:]) {
          Success(_) => {
            let pf : PersistedFile = {
              key: file.key,
              name: file.name,
              content_type: file.content_type,
              path: target,
            }
            // Effect pushes onto an existing array; a lone earlier text
            // field (or nothing) is replaced by the file array.
            match entries.get(file.key) {
              Some(Files(arr)) => arr.push(pf)
              Some(Texts(ts)) =>
                entries[file.key] = Mixed(
                  {
                    let xs : Array[PersistedEntry] = ts.map(t => EntryText(t))
                    xs.push(EntryFile(pf))
                    xs
                  },
                )
              Some(Mixed(xs)) => xs.push(EntryFile(pf))
              _ => entries[file.key] = Files([pf])
            }
            Success(())
          }
          Failure(err) =>
            Failure(
              MultipartError(reason=InternalError, message=err.to_string()),
            )
          FailureWithCleanup(err, c) =>
            FailureWithCleanup(
              MultipartError(reason=InternalError, message=err.to_string()),
              c,
            )
          Interrupted(r) => Interrupted(r)
          InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
          Defect(d) => Defect(d)
        }
      }
    }
  })
  res.map(_ => { entries, })
}

///|
/// Schema for a `PersistedFile` value (Effect Multipart.PersistedFileSchema).
pub fn Multipart::persisted_file_schema() -> @Schema.Schema[PersistedFile] {
  @Schema.Schema::struct4(
    @Schema.Field::required("key", @Schema.Schema::string()),
    @Schema.Field::required("name", @Schema.Schema::string()),
    @Schema.Field::required("contentType", @Schema.Schema::string()),
    @Schema.Field::required("path", @Schema.Schema::string()),
    build=(key, name, content_type, path) => { key, name, content_type, path, },
    deconstruct=f => (f.key, f.name, f.content_type, f.path),
  )
}

///|
/// Decode persisted multipart data using `schema`
/// (Effect Multipart.schemaPersisted).
pub fn[A] Multipart::schema_persisted(
  schema : @Schema.Schema[A],
  persisted : Persisted,
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> Result[A, @Schema.Issue] {
  schema.decode_result(persisted.to_json(), errors~, on_excess_property~)
}

///|
/// Parse and decode a JSON-encoded text field from persisted multipart data
/// using `schema` (Effect Multipart.schemaJson).
pub fn[A] Multipart::schema_json(
  schema : @Schema.Schema[A],
  persisted : Persisted,
  field : String,
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> Result[A, @Schema.Issue] {
  match persisted.get_field(field) {
    None => Err(@Schema.Issue::MissingKey.at([@Schema.PathSegment::Key(field)]))
    Some(raw) =>
      schema
      .decode_json_string_result(raw, errors~, on_excess_property~)
      .map_err(issue => issue.at([@Schema.PathSegment::Key(field)]))
  }
}

///|
/// Layer providing `MultipartLimits` under `MultipartLimits::tag()`
/// (Effect Multipart.limitsServices).
pub fn[E] Multipart::limits_services(
  limits : MultipartLimits,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(multipart_limits_tag, limits)
}
