/// - **Overlay**: builder-values — Low-level streaming RFC 7578 multipart/form-data parser (Effect MultipartParser).

///|
/// Metadata parsed from a multipart part's headers (Effect MultipartParser.PartInfo).
#derive(Eq, @debug.Debug)
pub(all) struct PartInfo {
  /// Form field name from Content-Disposition.
  name : String
  /// Uploaded filename from Content-Disposition, if present.
  filename : String?
  /// Media type of the part (defaults to "text/plain").
  content_type : String
  /// Additional parameters on Content-Type (e.g. charset).
  content_type_parameters : Map[String, String]
  /// Disposition type (e.g. "form-data").
  content_disposition : String
  /// Parameters on Content-Disposition (name, filename, ...).
  content_disposition_parameters : Map[String, String]
  /// Raw part headers keyed by lowercase header name.
  headers : Map[String, Array[String]]
}

///|
/// Which configured limit caused multipart parsing to abort.
#derive(Eq, @debug.Debug)
pub(all) enum MultipartLimit {
  MaxParts
  MaxTotalSize
  MaxPartSize
  MaxFieldSize
}

///|
/// Low-level parser error emitted by `MultipartParser`
/// (Effect MultipartParser.MultipartError).
#derive(Eq, @debug.Debug)
pub(all) enum MultipartParseError {
  /// Missing or malformed multipart boundary in Content-Type.
  InvalidBoundary
  /// Malformed part headers.
  BadHeaders(String)
  /// Missing or invalid Content-Disposition header or `name` parameter.
  InvalidDisposition
  /// A configured size or part-count limit was exceeded.
  ReachedLimit(MultipartLimit)
  /// Input ended before the closing `--<boundary>--` delimiter.
  EndNotReached
}

///|
pub impl Show for MultipartParseError with fn output(self, logger) {
  match self {
    InvalidBoundary => logger.write_string("InvalidBoundary")
    BadHeaders(msg) => logger.write_string("BadHeaders(\{msg})")
    InvalidDisposition => logger.write_string("InvalidDisposition")
    ReachedLimit(limit) =>
      logger.write_string("ReachedLimit(\{@debug.to_string(limit)})")
    EndNotReached => logger.write_string("EndNotReached")
  }
}

///|
/// Shared parser configuration (Effect MultipartParser.BaseConfig).
pub struct MultipartParserConfig {
  headers : Headers
  is_file : ((PartInfo) -> Bool)?
  max_parts : Int32?
  max_total_size : Int64?
  max_part_size : Int64?
  max_field_size : Int64?
}

///|
priv enum ParserPhase {
  Preamble
  Headers
  Body
  Done
  Stopped
}

///|
priv enum BoundaryMatch {
  NeedMore
  NextPart(Int32)
  Closing
  NotBoundary
}

///|
/// Streaming RFC 7578 `multipart/form-data` parser (Effect MultipartParser).
pub struct MultipartParser {
  priv boundary_delim : Bytes
  priv is_file_fn : (PartInfo) -> Bool
  priv on_field : (PartInfo, Bytes) -> Unit
  priv on_file : (PartInfo) -> (Bytes?) -> Unit
  priv on_error : (MultipartParseError) -> Unit
  priv on_done : () -> Unit
  priv max_parts : Int32?
  priv max_total_size : Int64?
  priv max_part_size : Int64?
  priv max_field_size : Int64
  priv mut phase : ParserPhase
  priv mut pending : Array[Byte]
  priv mut field_buf : Array[Byte]
  priv mut current_info : PartInfo?
  priv mut current_is_file : Bool
  priv mut current_file_cb : (Bytes?) -> Unit
  priv mut parts_count : Int32
  priv mut total_size : Int64
  priv mut part_size : Int64
}

///|
/// Default predicate classifying a multipart part as a file upload
/// (Effect MultipartParser.defaultIsFile): true when `filename` is present or
/// `content_type` is `application/octet-stream`.
pub fn MultipartParser::default_is_file(info : PartInfo) -> Bool {
  info.filename is Some(_) ||
  info.content_type.to_lower() == "application/octet-stream"
}

///|
/// Decode a multipart field's raw bytes into a string using UTF-8 (falling back
/// to ISO-8859-1 byte-to-char mapping if invalid UTF-8)
/// (Effect MultipartParser.decodeField).
pub fn MultipartParser::decode_field(
  info : PartInfo,
  value : BytesView,
) -> String {
  let charset = info.content_type_parameters
    .get("charset")
    .map(c => c.to_lower())
  if charset is Some("latin1") || charset is Some("iso-8859-1") {
    let sb = StringBuilder()
    for b in value {
      sb.write_char(b.to_int().unsafe_to_char())
    }
    return sb.to_string()
  }
  @utf8.decode(value) catch {
    _ => {
      let sb = StringBuilder()
      for b in value {
        sb.write_char(b.to_int().unsafe_to_char())
      }
      sb.to_string()
    }
  }
}

///|
fn parse_header_params(raw : String) -> (String, Map[String, String]) {
  let params : Map[String, String] = Map([])
  let chars = raw.to_array()
  let mut i = 0
  while i < chars.length() && chars[i] != ';' {
    i = i + 1
  }
  let main_val = trim_str(slice_chars(chars, 0, i)).to_lower()
  if i < chars.length() && chars[i] == ';' {
    i = i + 1
  }
  while i < chars.length() {
    while i < chars.length() &&
          (chars[i] == ' ' || chars[i] == '\t' || chars[i] == ';') {
      i = i + 1
    }
    if i >= chars.length() {
      break
    }
    let key_start = i
    while i < chars.length() && chars[i] != '=' && chars[i] != ';' {
      i = i + 1
    }
    let key = trim_str(slice_chars(chars, key_start, i)).to_lower()
    if i >= chars.length() || chars[i] != '=' {
      if i < chars.length() {
        i = i + 1
      }
      continue
    }
    i = i + 1
    while i < chars.length() && (chars[i] == ' ' || chars[i] == '\t') {
      i = i + 1
    }
    let value = if i < chars.length() && chars[i] == '"' {
      i = i + 1
      let sb = StringBuilder()
      while i < chars.length() && chars[i] != '"' {
        if chars[i] == '\\' && i + 1 < chars.length() {
          i = i + 1
          sb.write_char(chars[i])
          i = i + 1
        } else {
          sb.write_char(chars[i])
          i = i + 1
        }
      }
      if i < chars.length() && chars[i] == '"' {
        i = i + 1
      }
      sb.to_string()
    } else {
      let val_start = i
      while i < chars.length() && chars[i] != ';' {
        i = i + 1
      }
      trim_str(slice_chars(chars, val_start, i))
    }
    if key != "" {
      params[key] = value
    }
  }
  (main_val, params)
}

///|
fn extract_boundary(headers : Headers) -> String? {
  guard headers.get("content-type") is Some(ct) else { return None }
  let (media, params) = parse_header_params(ct)
  if !media.has_prefix("multipart/") {
    return None
  }
  match params.get("boundary") {
    Some(b) if b != "" && !b.contains_char('\r') && !b.contains_char('\n') =>
      Some(b)
    _ => None
  }
}

///|
fn decode_rfc5987(raw : String) -> String {
  // Format: charset'language'percent-encoded-value
  match raw.split_once("'") {
    Some((_charset, rest)) =>
      match rest.to_owned().split_once("'") {
        Some((_lang, encoded)) => percent_decode_or_self(encoded.to_owned())
        None => percent_decode_or_self(raw)
      }
    None => percent_decode_or_self(raw)
  }
}

///|
fn parse_part_headers(
  raw_bytes : Array[Byte],
) -> Result[PartInfo, MultipartParseError] {
  let text = @utf8.decode(Bytes::from_array(raw_bytes[:])) catch {
    _ => return Err(BadHeaders("part headers are not valid UTF-8"))
  }
  let headers : Map[String, Array[String]] = Map([])
  for raw_line in split_str(text, "\n") {
    let line = match raw_line.strip_suffix("\r") {
      Some(s) => s.to_owned()
      None => raw_line
    }
    if trim_str(line) == "" {
      continue
    }
    guard line.split_once(":") is Some((raw_name, raw_val)) else {
      return Err(BadHeaders("malformed header line: \{line}"))
    }
    let name = trim_str(raw_name.to_owned()).to_lower()
    let val = trim_str(raw_val.to_owned())
    if name == "" {
      return Err(BadHeaders("empty header name"))
    }
    match headers.get(name) {
      Some(existing) => existing.push(val)
      None => headers[name] = [val]
    }
  }
  // A missing Content-Disposition parses as the empty disposition, and a
  // non-`form-data` disposition may omit `name`; both become a field with an
  // empty key (Effect MultipartParser).
  let (disp, disp_params) = match headers.get("content-disposition") {
    Some(vals) if !vals.is_empty() => parse_header_params(vals[0])
    _ => ("", Map([]))
  }
  let has_disp = headers.get("content-disposition") is Some([_, ..])
  if has_disp && disp == "" {
    return Err(InvalidDisposition)
  }
  let field_name = match disp_params.get("name") {
    Some(n) => n
    None =>
      if disp == "form-data" {
        return Err(InvalidDisposition)
      } else {
        ""
      }
  }
  let filename : String? = match disp_params.get("filename*") {
    Some(ext_name) => Some(decode_rfc5987(ext_name))
    None => disp_params.get("filename")
  }
  let (content_type, ct_params) = match headers.get("content-type") {
    Some(vals) if !vals.is_empty() => parse_header_params(vals[0])
    _ => ("", Map([]))
  }
  Ok({
    name: field_name,
    filename,
    // Without a Content-Type, a part with a filename is a binary file.
    content_type: if content_type == "" {
      if filename is Some(_) {
        "application/octet-stream"
      } else {
        "text/plain"
      }
    } else {
      content_type
    },
    content_type_parameters: ct_params,
    content_disposition: disp,
    content_disposition_parameters: disp_params,
    headers,
  })
}

///|
fn find_subbytes(haystack : Array[Byte], needle : Bytes, from : Int32) -> Int32 {
  let nlen = needle.length()
  let hlen = haystack.length()
  if nlen == 0 {
    return from
  }
  if hlen < nlen || from > hlen - nlen {
    return -1
  }
  let first = needle[0]
  let limit = hlen - nlen
  for i = from; i <= limit; i = i + 1 {
    if haystack[i] == first {
      let mut ok = true
      for j = 1; j < nlen; j = j + 1 {
        if haystack[i + j] != needle[j] {
          ok = false
          break
        }
      }
      if ok {
        return i
      }
    }
  }
  -1
}

///|
fn slice_byte_array(arr : Array[Byte], start : Int32, end : Int32) -> Bytes {
  if start >= end {
    b""
  } else {
    Bytes::from_array(arr[start:end])
  }
}

///|
fn drop_prefix_bytes(arr : Array[Byte], count : Int32) -> Array[Byte] {
  if count <= 0 {
    return arr
  }
  if count >= arr.length() {
    return []
  }
  let out : Array[Byte] = []
  for i = count; i < arr.length(); i = i + 1 {
    out.push(arr[i])
  }
  out
}

///|
/// Create a streaming `MultipartParser` (Effect MultipartParser.make).
pub fn MultipartParser::make(
  headers~ : Headers,
  on_field~ : (PartInfo, Bytes) -> Unit,
  on_file~ : (PartInfo) -> (Bytes?) -> Unit,
  on_error~ : (MultipartParseError) -> Unit,
  on_done~ : () -> Unit,
  is_file? : (PartInfo) -> Bool,
  max_parts? : Int32,
  max_total_size? : Int64,
  max_part_size? : Int64,
  max_field_size~ : Int64 = 1048576L,
) -> MultipartParser {
  let noop_cb : (Bytes?) -> Unit = _ => ()
  let boundary = extract_boundary(headers)
  match boundary {
    None => {
      on_error(InvalidBoundary)
      {
        boundary_delim: b"",
        is_file_fn: is_file.unwrap_or(MultipartParser::default_is_file),
        on_field,
        on_file,
        on_error,
        on_done,
        max_parts,
        max_total_size,
        max_part_size,
        max_field_size,
        phase: Stopped,
        pending: [],
        field_buf: [],
        current_info: None,
        current_is_file: false,
        current_file_cb: noop_cb,
        parts_count: 0,
        total_size: 0L,
        part_size: 0L,
      }
    }
    Some(b) => {
      // Seed pending with \r\n so a leading "--boundary" matches "\r\n--boundary".
      let delim = @utf8.encode("\r\n--\{b}")
      {
        boundary_delim: delim,
        is_file_fn: is_file.unwrap_or(MultipartParser::default_is_file),
        on_field,
        on_file,
        on_error,
        on_done,
        max_parts,
        max_total_size,
        max_part_size,
        max_field_size,
        phase: Preamble,
        pending: [b'\r', b'\n'],
        field_buf: [],
        current_info: None,
        current_is_file: false,
        current_file_cb: noop_cb,
        parts_count: 0,
        total_size: 0L,
        part_size: 0L,
      }
    }
  }
}

///|
fn MultipartParser::fail(
  self : MultipartParser,
  err : MultipartParseError,
) -> Unit {
  if self.phase is (Stopped | Done) {
    return
  }
  let was_file_body = self.phase is Body && self.current_is_file
  self.phase = Stopped
  if was_file_body {
    (self.current_file_cb)(None)
  }
  (self.on_error)(err)
}

///|
fn MultipartParser::emit_body_bytes(
  self : MultipartParser,
  data : Bytes,
) -> Bool {
  if data.length() == 0 {
    return true
  }
  let len = data.length().to_int64()
  self.part_size = self.part_size + len
  if self.max_part_size is Some(limit) && self.part_size > limit {
    self.fail(ReachedLimit(MaxPartSize))
    return false
  }
  if self.current_is_file {
    (self.current_file_cb)(Some(data))
  } else {
    if self.field_buf.length().to_int64() + len > self.max_field_size {
      self.fail(ReachedLimit(MaxFieldSize))
      return false
    }
    for b in data {
      self.field_buf.push(b)
    }
  }
  true
}

///|
fn MultipartParser::finish_current_part(self : MultipartParser) -> Unit {
  if self.current_info is Some(info) {
    if self.current_is_file {
      (self.current_file_cb)(None)
    } else {
      let bytes = Bytes::from_array(self.field_buf[:])
      self.field_buf = []
      (self.on_field)(info, bytes)
    }
  }
  self.current_info = None
  self.current_is_file = false
  self.current_file_cb = _ => ()
  self.part_size = 0L
}

///|
fn classify_boundary_suffix(
  pending : Array[Byte],
  after : Int32,
  at_eof : Bool,
) -> BoundaryMatch {
  let rem = pending.length() - after
  if rem <= 0 {
    return if at_eof { NotBoundary } else { NeedMore }
  }
  let b0 = pending[after]
  if b0 == b'\n' {
    return NextPart(1)
  }
  if b0 == b'\r' {
    if rem < 2 {
      return if at_eof { NotBoundary } else { NeedMore }
    }
    return if pending[after + 1] == b'\n' { NextPart(2) } else { NotBoundary }
  }
  if b0 == b'-' {
    if rem < 2 {
      return if at_eof { NotBoundary } else { NeedMore }
    }
    if pending[after + 1] != b'-' {
      return NotBoundary
    }
    if rem == 2 {
      return if at_eof { Closing } else { NeedMore }
    }
    let b2 = pending[after + 2]
    if b2 == b'\n' {
      return Closing
    }
    if b2 == b'\r' {
      if rem < 4 {
        return if at_eof { NotBoundary } else { NeedMore }
      }
      return if pending[after + 3] == b'\n' { Closing } else { NotBoundary }
    }
    return NotBoundary
  }
  NotBoundary
}

///|
fn MultipartParser::process(self : MultipartParser, at_eof : Bool) -> Unit {
  let dlen = self.boundary_delim.length()
  while !(self.phase is (Done | Stopped)) {
    match self.phase {
      Preamble => {
        let pos = find_subbytes(self.pending, self.boundary_delim, 0)
        if pos >= 0 {
          match classify_boundary_suffix(self.pending, pos + dlen, at_eof) {
            NeedMore => {
              if pos > 0 {
                self.pending = drop_prefix_bytes(self.pending, pos)
              }
              break
            }
            NextPart(skip) => {
              self.pending = drop_prefix_bytes(self.pending, pos + dlen + skip)
              self.parts_count = self.parts_count + 1
              if self.max_parts is Some(limit) && self.parts_count > limit {
                self.fail(ReachedLimit(MaxParts))
                break
              }
              self.phase = Headers
            }
            Closing => {
              self.phase = Done
              self.pending = []
              (self.on_done)()
              break
            }
            NotBoundary =>
              self.pending = drop_prefix_bytes(self.pending, pos + dlen)
          }
        } else {
          // Keep at most dlen - 1 trailing bytes for boundary overlap.
          let keep = dlen - 1
          if self.pending.length() > keep {
            self.pending = drop_prefix_bytes(
              self.pending,
              self.pending.length() - keep,
            )
          }
          break
        }
      }
      Headers => {
        // Look for \r\n\r\n or \n\n in pending.
        let crlf_end = find_subbytes(self.pending, b"\r\n\r\n", 0)
        let lf_end = find_subbytes(self.pending, b"\n\n", 0)
        let (end_pos, skip_len) = if crlf_end >= 0 &&
          (lf_end < 0 || crlf_end <= lf_end) {
          (crlf_end, 4)
        } else if lf_end >= 0 {
          (lf_end, 2)
        } else {
          (-1, 0)
        }
        if end_pos < 0 {
          if self.pending.length() > 65536 {
            self.fail(BadHeaders("part headers exceed 64 KiB limit"))
          }
          break
        }
        let raw_hdrs : Array[Byte] = []
        for i = 0; i < end_pos; i = i + 1 {
          raw_hdrs.push(self.pending[i])
        }
        self.pending = drop_prefix_bytes(self.pending, end_pos + skip_len)
        match parse_part_headers(raw_hdrs) {
          Err(err) => {
            self.fail(err)
            break
          }
          Ok(info) => {
            self.current_info = Some(info)
            self.part_size = 0L
            self.field_buf = []
            self.current_is_file = (self.is_file_fn)(info)
            if self.current_is_file {
              self.current_file_cb = (self.on_file)(info)
            } else {
              self.current_file_cb = _ => ()
            }
            self.phase = Body
          }
        }
      }
      Body => {
        let pos = find_subbytes(self.pending, self.boundary_delim, 0)
        if pos >= 0 {
          match classify_boundary_suffix(self.pending, pos + dlen, at_eof) {
            NeedMore => {
              if pos > 0 {
                let chunk = slice_byte_array(self.pending, 0, pos)
                self.pending = drop_prefix_bytes(self.pending, pos)
                if !self.emit_body_bytes(chunk) {
                  break
                }
              }
              break
            }
            NextPart(skip) => {
              let chunk = slice_byte_array(self.pending, 0, pos)
              self.pending = drop_prefix_bytes(self.pending, pos + dlen + skip)
              if !self.emit_body_bytes(chunk) {
                break
              }
              self.finish_current_part()
              self.parts_count = self.parts_count + 1
              if self.max_parts is Some(limit) && self.parts_count > limit {
                self.fail(ReachedLimit(MaxParts))
                break
              }
              self.phase = Headers
            }
            Closing => {
              let chunk = slice_byte_array(self.pending, 0, pos)
              self.pending = []
              if !self.emit_body_bytes(chunk) {
                break
              }
              self.finish_current_part()
              self.phase = Done
              (self.on_done)()
              break
            }
            NotBoundary => {
              let chunk = slice_byte_array(self.pending, 0, pos + dlen)
              self.pending = drop_prefix_bytes(self.pending, pos + dlen)
              if !self.emit_body_bytes(chunk) {
                break
              }
            }
          }
        } else {
          // Emit all bytes except the last (dlen - 1) bytes that could start a boundary.
          let keep = dlen - 1
          if self.pending.length() > keep {
            let emit_len = self.pending.length() - keep
            let chunk = slice_byte_array(self.pending, 0, emit_len)
            self.pending = drop_prefix_bytes(self.pending, emit_len)
            if !self.emit_body_bytes(chunk) {
              break
            }
          }
          break
        }
      }
      Done | Stopped => break
    }
  }
}

///|
/// Feed the next chunk of raw request body bytes into the parser.
pub fn MultipartParser::write(
  self : MultipartParser,
  chunk : BytesView,
) -> Unit {
  if self.phase is (Done | Stopped) {
    return
  }
  self.total_size = self.total_size + chunk.length().to_int64()
  if self.max_total_size is Some(limit) && self.total_size > limit {
    self.fail(ReachedLimit(MaxTotalSize))
    return
  }
  for b in chunk {
    self.pending.push(b)
  }
  self.process(false)
}

///|
/// Signal end-of-stream; invokes `on_error(EndNotReached)` if the closing
/// boundary was not encountered.
pub fn MultipartParser::end(self : MultipartParser) -> Unit {
  if self.phase is (Done | Stopped) {
    return
  }
  self.process(true)
  if !(self.phase is (Done | Stopped)) {
    self.fail(EndNotReached)
  }
}
