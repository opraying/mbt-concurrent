/// - **Overlay**: raii-async — POSIX UStar / PAX 512-byte TAR archive encoder, decoder, and streaming channels.

///|
/// Category of a TAR archive error.
#derive(Eq, @debug.Debug)
pub(all) enum TarErrorKind {
  InvalidHeader
  Truncated
  SizeMismatch
  Unsupported
  BodyConsumed
}

///|
pub impl Show for TarErrorKind with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend TarErrorKind with Show::{output}

///|
/// Error raised when encoding or decoding a TAR archive fails.
#derive(Eq, @debug.Debug)
pub(all) suberror TarError {
  TarError(kind~ : TarErrorKind, message~ : String)
}

///|
/// Return the `TarErrorKind` of `self`.
pub fn TarError::kind(self : TarError) -> TarErrorKind {
  match self {
    TarError(kind~, ..) => kind
  }
}

///|
/// Return the diagnostic message of `self`.
pub fn TarError::message(self : TarError) -> String {
  match self {
    TarError(message~, ..) => message
  }
}

///|
/// Render `self` as a formatted diagnostic string.
pub fn TarError::to_string(self : TarError) -> String {
  match self {
    TarError(kind~, message~) => "TarError(\{kind}): \{message}"
  }
}

///|
pub impl Show for TarError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub extend TarError with Show::{output}

///|
/// Kind of filesystem entry stored in a TAR archive.
#derive(Eq, @debug.Debug)
pub(all) enum TarEntryType {
  File
  Directory
  Symlink
  Hardlink
  CharDevice
  BlockDevice
  Fifo
  Other
}

///|
pub impl Show for TarEntryType with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend TarEntryType with Show::{output}

///|
/// POSIX UStar / PAX metadata header for a TAR archive entry.
///
/// `uid` and `gid` are `Int32`: when a decoded archive holds a larger value
/// (PAX or GNU base-256), the field is `-1` and the exact decimal value is kept
/// in `pax["uid"]` / `pax["gid"]`; the encoder writes such a pair back
/// unchanged and rejects any other negative id. `mtime_secs` may be negative
/// (PAX or GNU base-256 times before 1970). `pax` holds the entry's
/// non-standard PAX records.
#derive(Eq, @debug.Debug)
pub(all) struct TarHeader {
  path : String
  entry_type : TarEntryType
  typeflag : Byte
  size : Int64
  mode : Int32
  uid : Int32
  gid : Int32
  uname : String
  gname : String
  mtime_secs : Int64
  link_target : String?
  pax : Map[String, String]
}

///|
pub impl Show for TarHeader with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend TarHeader with Show::{output}

///|
/// A TAR entry combining its `TarHeader` with either in-memory `content` or a streaming `body`.
pub(all) struct TarEntry {
  header : TarHeader
  content : Bytes?
  body : @Stream.Stream[Bytes, TarError]
}

///|
/// Namespace for POSIX UStar / PAX TAR archive constructors and codecs.
pub(all) struct Tar {}

///|
fn tar_typeflag(t : TarEntryType) -> Byte {
  match t {
    File => b'0'
    Hardlink => b'1'
    Symlink => b'2'
    CharDevice => b'3'
    BlockDevice => b'4'
    Directory => b'5'
    Fifo => b'6'
    Other => b'0'
  }
}

///|
fn tar_entry_type(flag : Byte, path : String) -> TarEntryType {
  if flag == b'\x00' {
    if path.has_suffix("/") {
      Directory
    } else {
      File
    }
  } else if flag == b'0' || flag == b'7' {
    File
  } else if flag == b'1' {
    Hardlink
  } else if flag == b'2' {
    Symlink
  } else if flag == b'3' {
    CharDevice
  } else if flag == b'4' {
    BlockDevice
  } else if flag == b'5' {
    Directory
  } else if flag == b'6' {
    Fifo
  } else {
    Other
  }
}

///|
fn tar_is_header_only(t : TarEntryType) -> Bool {
  match t {
    File | Other => false
    _ => true
  }
}

///|
fn tar_make_header(
  path : String,
  entry_type : TarEntryType,
  size : Int64,
  mode : Int32,
  uid : Int32,
  gid : Int32,
  uname : String,
  gname : String,
  mtime_secs : Int64,
  link_target : String?,
  pax : Map[String, String],
) -> TarHeader {
  {
    path,
    entry_type,
    typeflag: tar_typeflag(entry_type),
    size,
    mode,
    uid,
    gid,
    uname,
    gname,
    mtime_secs,
    link_target,
    pax,
  }
}

///|
/// Create a regular file `TarEntry` from in-memory bytes.
pub fn Tar::file(
  path : String,
  content : BytesView,
  mode~ : Int32 = 0o644,
  uid~ : Int32 = 0,
  gid~ : Int32 = 0,
  uname~ : String = "",
  gname~ : String = "",
  mtime_secs~ : Int64 = 0L,
  pax~ : Map[String, String] = Map([]),
) -> TarEntry {
  let owned = content.to_owned()
  let header = tar_make_header(
    path,
    File,
    owned.length().to_int64(),
    mode,
    uid,
    gid,
    uname,
    gname,
    mtime_secs,
    None,
    pax,
  )
  let body = if owned.length() == 0 {
    @Stream.Stream::empty()
  } else {
    @Stream.Stream::succeed(owned)
  }
  { header, content: Some(owned), body, }
}

///|
/// Create a regular file `TarEntry` from UTF-8 text.
pub fn Tar::file_string(
  path : String,
  content : StringView,
  mode~ : Int32 = 0o644,
  uid~ : Int32 = 0,
  gid~ : Int32 = 0,
  uname~ : String = "",
  gname~ : String = "",
  mtime_secs~ : Int64 = 0L,
  pax~ : Map[String, String] = Map([]),
) -> TarEntry {
  Tar::file(
    path,
    @utf8.encode(content),
    mode~,
    uid~,
    gid~,
    uname~,
    gname~,
    mtime_secs~,
    pax~,
  )
}

///|
/// Create a regular file `TarEntry` whose bytes are streamed from `body` with known byte `size`.
pub fn Tar::file_stream(
  path : String,
  size : Int64,
  body : @Stream.Stream[Bytes, TarError],
  mode~ : Int32 = 0o644,
  uid~ : Int32 = 0,
  gid~ : Int32 = 0,
  uname~ : String = "",
  gname~ : String = "",
  mtime_secs~ : Int64 = 0L,
  pax~ : Map[String, String] = Map([]),
) -> TarEntry {
  let header = tar_make_header(
    path,
    File,
    size,
    mode,
    uid,
    gid,
    uname,
    gname,
    mtime_secs,
    None,
    pax,
  )
  { header, content: None, body, }
}

///|
/// Create a directory `TarEntry` (ensuring non-empty paths end with `/`).
pub fn Tar::directory(
  path : String,
  mode~ : Int32 = 0o755,
  uid~ : Int32 = 0,
  gid~ : Int32 = 0,
  uname~ : String = "",
  gname~ : String = "",
  mtime_secs~ : Int64 = 0L,
  pax~ : Map[String, String] = Map([]),
) -> TarEntry {
  let norm = if path.is_empty() || path.has_suffix("/") {
    path
  } else {
    path + "/"
  }
  let header = tar_make_header(
    norm,
    Directory,
    0L,
    mode,
    uid,
    gid,
    uname,
    gname,
    mtime_secs,
    None,
    pax,
  )
  { header, content: Some(b""), body: @Stream.Stream::empty(), }
}

///|
/// Create a symbolic link `TarEntry` pointing at `target`.
pub fn Tar::symlink(
  path : String,
  target : String,
  mode~ : Int32 = 0o777,
  uid~ : Int32 = 0,
  gid~ : Int32 = 0,
  uname~ : String = "",
  gname~ : String = "",
  mtime_secs~ : Int64 = 0L,
  pax~ : Map[String, String] = Map([]),
) -> TarEntry {
  let header = tar_make_header(
    path,
    Symlink,
    0L,
    mode,
    uid,
    gid,
    uname,
    gname,
    mtime_secs,
    Some(target),
    pax,
  )
  { header, content: Some(b""), body: @Stream.Stream::empty(), }
}

///|
/// Create a hard link `TarEntry` pointing at `target`.
pub fn Tar::hardlink(
  path : String,
  target : String,
  mode~ : Int32 = 0o644,
  uid~ : Int32 = 0,
  gid~ : Int32 = 0,
  uname~ : String = "",
  gname~ : String = "",
  mtime_secs~ : Int64 = 0L,
  pax~ : Map[String, String] = Map([]),
) -> TarEntry {
  let header = tar_make_header(
    path,
    Hardlink,
    0L,
    mode,
    uid,
    gid,
    uname,
    gname,
    mtime_secs,
    Some(target),
    pax,
  )
  { header, content: Some(b""), body: @Stream.Stream::empty(), }
}

///|
fn tar_write_bytes(
  block : FixedArray[Byte],
  offset : Int32,
  max_len : Int32,
  data : Bytes,
) -> Unit {
  let n = if data.length() < max_len { data.length() } else { max_len }
  for i in 0..<n {
    block[offset + i] = data[i]
  }
}

///|
fn tar_write_octal(
  block : FixedArray[Byte],
  offset : Int32,
  width : Int32,
  value : Int64,
) -> Unit {
  let v = if value < 0L { 0L } else { value }
  let digits_len = width - 1
  let mut cur = v
  for i in 0..<digits_len {
    let idx = offset + digits_len - 1 - i
    let d = (cur & 7L).to_int()
    block[idx] = (48 + d).to_byte()
    cur = cur >> 3
  }
  block[offset + digits_len] = b'\x00'
}

///|
fn tar_is_ascii(s : String) -> Bool {
  for ch in s {
    let cp = ch.to_int()
    if cp == 0 || cp >= 128 {
      return false
    }
  }
  true
}

///|
fn tar_to_ascii_trunc(s : String, max_len : Int32) -> String {
  let buf = StringBuilder()
  let mut count = 0
  for ch in s {
    let cp = ch.to_int()
    if cp > 0 && cp < 128 {
      if count >= max_len {
        break
      }
      buf.write_char(ch)
      count += 1
    }
  }
  buf.to_string()
}

///|
fn tar_split_path(path : String) -> (String, String)? {
  if !tar_is_ascii(path) {
    return None
  }
  let bytes = @utf8.encode(path)
  let len = bytes.length()
  if len <= 100 {
    return None
  }
  let mut limit = if len > 156 { 156 } else { len }
  if limit == len && bytes[limit - 1] == b'/' {
    limit -= 1
  }
  let mut slash = -1
  let mut i = limit - 1
  while i >= 0 {
    if bytes[i] == b'/' {
      slash = i
      break
    }
    i -= 1
  }
  if slash <= 0 || len - slash - 1 > 100 {
    return None
  }
  let prefix = @utf8.decode_lossy(bytes[:slash])
  let name = @utf8.decode_lossy(bytes[slash + 1:])
  Some((prefix, name))
}

///|
fn tar_padding_len(size : Int64) -> Int64 {
  let rem = size % 512L
  if rem == 0L {
    0L
  } else {
    512L - rem
  }
}

///|
fn tar_format_pax_record(key : String, value : String) -> Bytes {
  let payload = " \{key}=\{value}\n"
  let payload_bytes = @utf8.encode(payload)
  let mut total = payload_bytes.length() + 1
  while true {
    let len_str = total.to_string()
    let candidate = len_str.length() + payload_bytes.length()
    if candidate == total {
      return @utf8.encode(len_str + payload)
    }
    total = candidate
  }
  b""
}

///|
fn tar_build_raw_header(
  name : String,
  prefix : String,
  typeflag : Byte,
  size : Int64,
  mode : Int32,
  uid : Int32,
  gid : Int32,
  uname : String,
  gname : String,
  mtime_secs : Int64,
  link_target : String,
) -> Bytes {
  let block : FixedArray[Byte] = FixedArray::make(512, b'\x00')
  tar_write_bytes(block, 0, 100, @utf8.encode(name))
  tar_write_octal(block, 100, 8, (mode & 0o7777).to_int64())
  tar_write_octal(block, 108, 8, uid.to_int64())
  tar_write_octal(block, 116, 8, gid.to_int64())
  tar_write_octal(block, 124, 12, size)
  tar_write_octal(block, 136, 12, mtime_secs)
  // Fill checksum field with spaces (0x20) before summing.
  for i in 148..<156 {
    block[i] = b' '
  }
  block[156] = typeflag
  tar_write_bytes(block, 157, 100, @utf8.encode(link_target))
  // UStar magic "ustar\0" + version "00".
  tar_write_bytes(block, 257, 6, b"ustar\x00")
  block[263] = b'0'
  block[264] = b'0'
  tar_write_bytes(block, 265, 32, @utf8.encode(uname))
  tar_write_bytes(block, 297, 32, @utf8.encode(gname))
  tar_write_octal(block, 329, 8, 0L)
  tar_write_octal(block, 337, 8, 0L)
  tar_write_bytes(block, 345, 155, @utf8.encode(prefix))
  let mut sum = 0
  for i in 0..<512 {
    sum += block[i].to_int()
  }
  // Checksum: 6 octal digits + NUL + space.
  let mut cur = sum
  for i in 0..<6 {
    block[148 + 5 - i] = (48 + (cur & 7)).to_byte()
    cur = cur >> 3
  }
  block[154] = b'\x00'
  block[155] = b' '
  Bytes::from_array(block)
}

///|
fn tar_write_padding(buf : Buffer, size : Int64) -> Unit {
  let rem = (size % 512L).to_int()
  if rem != 0 {
    let pad = 512 - rem
    for _ in 0..<pad {
      buf.write_byte(b'\x00')
    }
  }
}

///|
fn tar_encode_header_blocks(buf : Buffer, h : TarHeader) -> Unit raise TarError {
  if h.path.is_empty() {
    raise TarError(kind=InvalidHeader, message="TAR entry path cannot be empty")
  }
  if h.size < 0L {
    raise TarError(
      kind=InvalidHeader,
      message="TAR entry size cannot be negative",
    )
  }
  let max_octal_7 = 0o7777777
  let max_octal_11 = 0o77777777777L
  let path_bytes = @utf8.encode(h.path)
  let link = h.link_target.unwrap_or("")
  let link_bytes = @utf8.encode(link)
  let uname_bytes = @utf8.encode(h.uname)
  let gname_bytes = @utf8.encode(h.gname)
  let split = tar_split_path(h.path)
  let path_fits = split is Some(_) ||
    (path_bytes.length() <= 100 && tar_is_ascii(h.path))
  let link_fits = link_bytes.length() <= 100 && tar_is_ascii(link)
  let uname_fits = uname_bytes.length() <= 32 && tar_is_ascii(h.uname)
  let gname_fits = gname_bytes.length() <= 32 && tar_is_ascii(h.gname)
  let uid_needs_pax = h.uid < 0 || h.uid > max_octal_7
  let gid_needs_pax = h.gid < 0 || h.gid > max_octal_7
  let size_needs_pax = h.size > max_octal_11
  let mtime_needs_pax = h.mtime_secs < 0L || h.mtime_secs > max_octal_11
  let pax_records : Map[String, String] = Map([])
  for k, v in h.pax {
    pax_records.set(k, v)
  }
  if !path_fits {
    pax_records.set("path", h.path)
  }
  if !link.is_empty() && !link_fits {
    pax_records.set("linkpath", link)
  }
  if !uname_fits {
    pax_records.set("uname", h.uname)
  }
  if !gname_fits {
    pax_records.set("gname", h.gname)
  }
  if size_needs_pax {
    pax_records.set("size", h.size.to_string())
  }
  // A negative uid/gid stands for a value above Int32 kept in `pax` (see
  // `Tar::decode`); otherwise the header field is authoritative.
  tar_resolve_id_pax(pax_records, "uid", h.uid)
  tar_resolve_id_pax(pax_records, "gid", h.gid)
  if mtime_needs_pax {
    pax_records.set("mtime", h.mtime_secs.to_string())
  }
  if !pax_records.is_empty() {
    let pax_buf = Buffer()
    let pax_keys : Array[String] = []
    for k, _ in pax_records {
      pax_keys.push(k)
    }
    pax_keys.sort()
    for k in pax_keys {
      match pax_records.get(k) {
        Some(v) => pax_buf.write_bytesview(tar_format_pax_record(k, v))
        None => ()
      }
    }
    let pax_bytes = pax_buf.to_bytes()
    let pax_hdr = tar_build_raw_header(
      "PaxHeaders.0/entry",
      "",
      b'x',
      pax_bytes.length().to_int64(),
      0o644,
      0,
      0,
      "",
      "",
      0L,
      "",
    )
    buf.write_bytesview(pax_hdr)
    buf.write_bytesview(pax_bytes)
    tar_write_padding(buf, pax_bytes.length().to_int64())
  }
  let (ustar_prefix, ustar_name) = match split {
    Some((p, n)) => (p, n)
    None =>
      ("", if path_fits { h.path } else { tar_to_ascii_trunc(h.path, 100) })
  }
  let ustar_size = if size_needs_pax { 0L } else { h.size }
  let ustar_uid = if uid_needs_pax { 0 } else { h.uid }
  let ustar_gid = if gid_needs_pax { 0 } else { h.gid }
  let ustar_mtime = if mtime_needs_pax { 0L } else { h.mtime_secs }
  let ustar_link = if link_fits { link } else { tar_to_ascii_trunc(link, 100) }
  let ustar_uname = if uname_fits {
    h.uname
  } else {
    tar_to_ascii_trunc(h.uname, 32)
  }
  let ustar_gname = if gname_fits {
    h.gname
  } else {
    tar_to_ascii_trunc(h.gname, 32)
  }
  let hdr_block = tar_build_raw_header(
    ustar_name,
    ustar_prefix,
    h.typeflag,
    ustar_size,
    h.mode,
    ustar_uid,
    ustar_gid,
    ustar_uname,
    ustar_gname,
    ustar_mtime,
    ustar_link,
  )
  buf.write_bytesview(hdr_block)
}

///|
fn tar_is_zero_block(block : BytesView) -> Bool {
  for i in 0..<block.length() {
    if block[i] != b'\x00' {
      return false
    }
  }
  true
}

///|
fn tar_read_cstr(block : BytesView, start : Int32, len : Int32) -> String {
  let mut end = start
  let limit = start + len
  while end < limit && block[end] != b'\x00' {
    end += 1
  }
  @utf8.decode_lossy(block[start:end])
}

///|
fn tar_parse_octal_field(
  block : BytesView,
  start : Int32,
  len : Int32,
) -> Int64 raise TarError {
  if len > 0 && (block[start].to_int() & 0x80) != 0 {
    let first = block[start].to_int()
    if (first & 0x40) != 0 {
      raise TarError(
        kind=InvalidHeader,
        message="Negative base-256 TAR header field",
      )
    }
    let mut acc : Int64 = (first & 0x7F).to_int64()
    for i in 1..<len {
      if acc > 0x007F_FFFF_FFFF_FFFFL {
        raise TarError(
          kind=InvalidHeader,
          message="Base-256 TAR header field overflow",
        )
      }
      acc = (acc << 8) | block[start + i].to_int().to_int64()
    }
    return acc
  }
  let mut i = start
  let end = start + len
  while i < end && (block[i] == b' ' || block[i] == b'\x00') {
    i += 1
  }
  if i >= end {
    return 0L
  }
  let mut acc : Int64 = 0L
  while i < end && block[i] != b'\x00' && block[i] != b' ' {
    let b = block[i].to_int()
    if b < 48 || b > 55 {
      raise TarError(
        kind=InvalidHeader,
        message="Invalid octal digit in TAR header field",
      )
    }
    acc = (acc << 3) | (b - 48).to_int64()
    i += 1
  }
  acc
}

///|
/// Like `tar_parse_octal_field`, but accepts negative GNU base-256 numbers
/// (two's complement, sign in bit 6 of the first byte).
fn tar_parse_signed_field(
  block : BytesView,
  start : Int32,
  len : Int32,
) -> Int64 raise TarError {
  if len == 0 || (block[start].to_int() & 0xC0) != 0xC0 {
    return tar_parse_octal_field(block, start, len)
  }
  // Read the magnitude minus one from the inverted bytes.
  let mut acc : Int64 = 0L
  for i in 0..<len {
    let mut c = block[start + i].to_int() ^ 0xFF
    if i == 0 {
      c = c & 0x7F
    }
    if acc > 0x007F_FFFF_FFFF_FFFFL {
      raise TarError(
        kind=InvalidHeader,
        message="Base-256 TAR header field overflow",
      )
    }
    acc = (acc << 8) | c.to_int64()
  }
  -acc - 1L
}

///|
fn tar_resolve_id_pax(
  pax_records : Map[String, String],
  key : String,
  value : Int32,
) -> Unit raise TarError {
  if value >= 0 {
    if value > 0o7777777 {
      pax_records.set(key, value.to_string())
    } else {
      pax_records.remove(key)
    }
    return
  }
  match pax_records.get(key) {
    Some(v) if !v.is_empty() => ignore(tar_parse_pax_int64(key, v))
    _ =>
      raise TarError(
        kind=InvalidHeader,
        message="TAR \{key} cannot be negative (use -1 with pax[\"\{key}\"] for values above Int32)",
      )
  }
}

///|
fn tar_id_or_pax(
  value : Int64,
  key : String,
  pax : Map[String, String],
) -> Int32 {
  if value > 2147483647L {
    pax.set(key, value.to_string())
    -1
  } else {
    value.to_int()
  }
}

///|
fn tar_verify_checksum(block : BytesView) -> Unit raise TarError {
  let expected = tar_parse_octal_field(block, 148, 8)
  let mut unsigned_sum : Int64 = 0L
  let mut signed_sum : Int64 = 0L
  for i in 0..<512 {
    let b = if i >= 148 && i < 156 { 32 } else { block[i].to_int() }
    unsigned_sum += b.to_int64()
    let sb = if b >= 128 { b - 256 } else { b }
    signed_sum += sb.to_int64()
  }
  if unsigned_sum != expected && signed_sum != expected {
    raise TarError(
      kind=InvalidHeader,
      message="TAR header checksum mismatch (expected \{expected}, computed \{unsigned_sum})",
    )
  }
}

///|
fn tar_parse_pax_records(
  data : BytesView,
) -> Map[String, String] raise TarError {
  let records : Map[String, String] = Map([])
  let len = data.length()
  let mut offset = 0
  while offset < len {
    let mut space = offset
    while space < len && space - offset < 16 && data[space] != b' ' {
      space += 1
    }
    if space == offset || space >= len || data[space] != b' ' {
      raise TarError(kind=InvalidHeader, message="Malformed PAX record")
    }
    let max_rec = (len - offset).to_int64()
    let mut rec_len : Int64 = 0L
    for j in offset..<space {
      let b = data[j].to_int()
      if b < 48 || b > 57 {
        raise TarError(kind=InvalidHeader, message="Invalid PAX record length")
      }
      rec_len = rec_len * 10L + (b - 48).to_int64()
      if rec_len > max_rec {
        raise TarError(
          kind=InvalidHeader,
          message="PAX record length exceeds payload",
        )
      }
    }
    let rec_len_i = rec_len.to_int()
    let end = offset + rec_len_i
    if rec_len_i < 5 || end > len || space + 1 >= end || data[end - 1] != b'\n' {
      raise TarError(kind=InvalidHeader, message="Malformed PAX record")
    }
    let record = data[space + 1:end - 1]
    let mut eq = -1
    for j in 0..<record.length() {
      if record[j] == b'=' {
        eq = j
        break
      }
    }
    if eq <= 0 {
      raise TarError(kind=InvalidHeader, message="Malformed PAX record")
    }
    let key = @utf8.decode_lossy(record[:eq])
    let value = @utf8.decode_lossy(record[eq + 1:])
    records.set(key, value)
    offset = end
  }
  records
}

///|
fn tar_parse_pax_int64(key : String, value : String) -> Int64 raise TarError {
  if value.is_empty() {
    raise TarError(kind=InvalidHeader, message="Invalid PAX \{key}")
  }
  let mut acc : Int64 = 0L
  for ch in value {
    if ch < '0' || ch > '9' {
      raise TarError(kind=InvalidHeader, message="Invalid PAX \{key}: \{value}")
    }
    let digit = (ch.to_int() - '0'.to_int()).to_int64()
    if acc > (9223372036854775807L - digit) / 10L {
      raise TarError(
        kind=InvalidHeader,
        message="PAX \{key} integer overflow: \{value}",
      )
    }
    acc = acc * 10L + digit
  }
  acc
}

///|
fn tar_parse_pax_mtime_secs(value : String) -> Int64 raise TarError {
  let chars = value.to_array()
  if chars.is_empty() {
    raise TarError(kind=InvalidHeader, message="Invalid PAX mtime")
  }
  let mut i = 0
  let neg = if chars[0] == '-' {
    i = 1
    true
  } else {
    false
  }
  if i >= chars.length() || chars[i] < '0' || chars[i] > '9' {
    raise TarError(kind=InvalidHeader, message="Invalid PAX mtime: \{value}")
  }
  let mut secs : Int64 = 0L
  while i < chars.length() && chars[i] >= '0' && chars[i] <= '9' {
    let digit = (chars[i].to_int() - '0'.to_int()).to_int64()
    if secs > (9223372036854775807L - digit) / 10L {
      raise TarError(
        kind=InvalidHeader,
        message="PAX mtime integer overflow: \{value}",
      )
    }
    secs = secs * 10L + digit
    i += 1
  }
  let mut has_nonzero_frac = false
  if i < chars.length() {
    if chars[i] != '.' {
      raise TarError(kind=InvalidHeader, message="Invalid PAX mtime: \{value}")
    }
    i += 1
    if i >= chars.length() {
      raise TarError(kind=InvalidHeader, message="Invalid PAX mtime: \{value}")
    }
    while i < chars.length() {
      if chars[i] < '0' || chars[i] > '9' {
        raise TarError(
          kind=InvalidHeader,
          message="Invalid PAX mtime: \{value}",
        )
      }
      if chars[i] != '0' {
        has_nonzero_frac = true
      }
      i += 1
    }
  }
  if neg {
    if has_nonzero_frac {
      -secs - 1L
    } else {
      -secs
    }
  } else {
    secs
  }
}

///|
fn tar_has_bytes(block : BytesView, offset : Int32, expected : Bytes) -> Bool {
  if offset + expected.length() > block.length() {
    return false
  }
  for i in 0..<expected.length() {
    if block[offset + i] != expected[i] {
      return false
    }
  }
  true
}

///|
priv struct TarRawHeader {
  typeflag : Byte
  mut path : String
  mut link_target : String
  mut size : Int64
  mode : Int32
  // Kept as Int64 so values above Int32 survive until `build_header`.
  mut uid : Int64
  mut gid : Int64
  mut uname : String
  mut gname : String
  mut mtime_secs : Int64
}

///|
fn tar_parse_raw_header(block : BytesView) -> TarRawHeader raise TarError {
  tar_verify_checksum(block)
  let is_ustar = tar_has_bytes(block, 257, b"ustar\x00")
  let is_gnu = !is_ustar && tar_has_bytes(block, 257, b"ustar ")
  let typeflag = block[156]
  let mut path = tar_read_cstr(block, 0, 100)
  let link_target = tar_read_cstr(block, 157, 100)
  let size = tar_parse_octal_field(block, 124, 12)
  let mode = (tar_parse_octal_field(block, 100, 8) & 0o7777L).to_int()
  let uid = tar_parse_octal_field(block, 108, 8)
  let gid = tar_parse_octal_field(block, 116, 8)
  // GNU base-256 mtimes may be negative (before 1970); other fields may not.
  let mtime_secs = tar_parse_signed_field(block, 136, 12)
  let mut uname = ""
  let mut gname = ""
  if is_ustar || is_gnu {
    uname = tar_read_cstr(block, 265, 32)
    gname = tar_read_cstr(block, 297, 32)
  }
  if is_ustar {
    let prefix_len = if tar_has_bytes(block, 508, b"tar\x00") {
      131
    } else {
      155
    }
    let prefix = tar_read_cstr(block, 345, prefix_len)
    if !prefix.is_empty() {
      path = prefix + "/" + path
    }
  }
  {
    typeflag,
    path,
    link_target,
    size,
    mode,
    uid,
    gid,
    uname,
    gname,
    mtime_secs,
  }
}

///|
priv struct TarByteQueue {
  mut chunks : Array[Bytes]
  mut head : Int32
  mut offset : Int32
  mut length : Int32
}

///|
fn TarByteQueue::new() -> TarByteQueue {
  { chunks: [], head: 0, offset: 0, length: 0, }
}

///|
fn TarByteQueue::push(self : TarByteQueue, chunk : Bytes) -> Unit {
  if chunk.length() == 0 {
    return
  }
  self.chunks.push(chunk)
  self.length += chunk.length()
}

///|
fn TarByteQueue::take_some(self : TarByteQueue, max : Int32) -> Bytes {
  let chunk = self.chunks[self.head]
  let avail = chunk.length() - self.offset
  if max < avail {
    let out = chunk[self.offset:self.offset + max].to_owned()
    self.offset += max
    self.length -= max
    return out
  }
  let out = if self.offset == 0 {
    chunk
  } else {
    chunk[self.offset:].to_owned()
  }
  self.head += 1
  self.offset = 0
  self.length -= avail
  if self.head == self.chunks.length() {
    self.chunks = []
    self.head = 0
  } else if self.head >= 256 {
    let next : Array[Bytes] = []
    for i in self.head..<self.chunks.length() {
      next.push(self.chunks[i])
    }
    self.chunks = next
    self.head = 0
  }
  out
}

///|
fn TarByteQueue::take(self : TarByteQueue, n : Int32) -> Bytes {
  if n <= 0 {
    return b""
  }
  let first = self.take_some(n)
  if first.length() == n {
    return first
  }
  let buf = Buffer(capacity=n)
  buf.write_bytesview(first)
  let mut filled = first.length()
  while filled < n {
    let part = self.take_some(n - filled)
    buf.write_bytesview(part)
    filled += part.length()
  }
  buf.to_bytes()
}

///|
fn TarByteQueue::peek(self : TarByteQueue, n : Int32) -> Bytes {
  if n <= 0 {
    return b""
  }
  let first_chunk = self.chunks[self.head]
  let first_avail = first_chunk.length() - self.offset
  if n <= first_avail {
    return first_chunk[self.offset:self.offset + n].to_owned()
  }
  let buf = Buffer(capacity=n)
  buf.write_bytesview(first_chunk[self.offset:])
  let mut rem = n - first_avail
  let mut idx = self.head + 1
  while rem > 0 && idx < self.chunks.length() {
    let c = self.chunks[idx]
    if rem <= c.length() {
      buf.write_bytesview(c[:rem])
      rem = 0
    } else {
      buf.write_bytesview(c)
      rem -= c.length()
    }
    idx += 1
  }
  buf.to_bytes()
}

///|
fn TarByteQueue::clear(self : TarByteQueue) -> Unit {
  self.chunks = []
  self.head = 0
  self.offset = 0
  self.length = 0
}

///|
priv enum TarAdvance[A] {
  Item(A)
  NeedInput
  Eof
}

///|
priv struct TarStreamDecoder {
  queue : TarByteQueue
  mut ended : Bool
  mut finished : Bool
  mut closed : Bool
  mut generation : Int32
  mut remaining : Int64
  mut pad : Int64
  mut skip : Int64
  mut zero_block : Bool
  mut has_meta : Bool
  mut meta_typeflag : Byte
  mut meta_size : Int64
  mut pending_pax : Map[String, String]?
  global_pax : Map[String, String]
  mut gnu_long_name : String?
  mut gnu_long_link : String?
}

///|
fn TarStreamDecoder::new() -> TarStreamDecoder {
  {
    queue: TarByteQueue::new(),
    ended: false,
    finished: false,
    closed: false,
    generation: 0,
    remaining: 0L,
    pad: 0L,
    skip: 0L,
    zero_block: false,
    has_meta: false,
    meta_typeflag: b'\x00',
    meta_size: 0L,
    pending_pax: None,
    global_pax: Map([]),
    gnu_long_name: None,
    gnu_long_link: None,
  }
}

///|
fn TarStreamDecoder::push(self : TarStreamDecoder, chunk : Bytes) -> Unit {
  if !self.finished && !self.closed {
    self.queue.push(chunk)
  }
}

///|
fn TarStreamDecoder::end(self : TarStreamDecoder) -> Unit {
  self.ended = true
}

///|
fn TarStreamDecoder::close(self : TarStreamDecoder) -> Unit {
  self.closed = true
  self.generation += 1
  self.queue.clear()
}

///|
fn[A] TarStreamDecoder::need_input(
  self : TarStreamDecoder,
) -> TarAdvance[A] raise TarError {
  if self.ended {
    raise TarError(kind=Truncated, message="Truncated TAR archive")
  }
  NeedInput
}

///|
fn[A] TarStreamDecoder::finish(
  self : TarStreamDecoder,
) -> TarAdvance[A] raise TarError {
  if !self.finished &&
    (
      self.pending_pax is Some(_) ||
      self.gnu_long_name is Some(_) ||
      self.gnu_long_link is Some(_)
    ) {
    raise TarError(
      kind=Truncated,
      message="Extended TAR header without following entry",
    )
  }
  self.finished = true
  self.queue.clear()
  Eof
}

///|
fn TarStreamDecoder::add_global(
  self : TarStreamDecoder,
  records : Map[String, String],
) -> Unit {
  for k, v in records {
    if k == "path" || k == "linkpath" || k == "size" {
      continue
    }
    if v.is_empty() {
      self.global_pax.remove(k)
    } else {
      self.global_pax.set(k, v)
    }
  }
}

///|
fn TarStreamDecoder::build_header(
  self : TarStreamDecoder,
  raw : TarRawHeader,
) -> TarHeader raise TarError {
  let merged : Map[String, String] = Map([])
  for k, v in self.global_pax {
    merged.set(k, v)
  }
  match self.pending_pax {
    Some(p) =>
      for k, v in p {
        merged.set(k, v)
      }
    None => ()
  }
  let rest_pax : Map[String, String] = Map([])
  for k, v in merged {
    if k.has_prefix("GNU.sparse.") {
      raise TarError(
        kind=Unsupported,
        message="GNU sparse files are not supported",
      )
    }
    if k == "path" {
      if !v.is_empty() {
        raw.path = v
      }
    } else if k == "linkpath" {
      if !v.is_empty() {
        raw.link_target = v
      }
    } else if k == "uname" {
      if !v.is_empty() {
        raw.uname = v
      }
    } else if k == "gname" {
      if !v.is_empty() {
        raw.gname = v
      }
    } else if k == "size" {
      if !v.is_empty() {
        raw.size = tar_parse_pax_int64("size", v)
      }
    } else if k == "uid" {
      if !v.is_empty() {
        raw.uid = tar_parse_pax_int64("uid", v)
      }
    } else if k == "gid" {
      if !v.is_empty() {
        raw.gid = tar_parse_pax_int64("gid", v)
      }
    } else if k == "mtime" {
      if !v.is_empty() {
        raw.mtime_secs = tar_parse_pax_mtime_secs(v)
      }
    } else {
      rest_pax.set(k, v)
    }
  }
  match self.gnu_long_name {
    Some(ln) => if !ln.is_empty() { raw.path = ln }
    None => ()
  }
  match self.gnu_long_link {
    Some(ll) => if !ll.is_empty() { raw.link_target = ll }
    None => ()
  }
  self.pending_pax = None
  self.gnu_long_name = None
  self.gnu_long_link = None
  let entry_type = tar_entry_type(raw.typeflag, raw.path)
  let effective_size = if tar_is_header_only(entry_type) {
    0L
  } else {
    raw.size
  }
  let link_target = if raw.link_target.is_empty() {
    None
  } else {
    Some(raw.link_target)
  }
  // A uid or gid above Int32 does not fit `TarHeader`: report -1 and keep
  // the exact decimal value under `pax["uid"]` / `pax["gid"]`, which the
  // encoder writes back unchanged.
  let uid = tar_id_or_pax(raw.uid, "uid", rest_pax)
  let gid = tar_id_or_pax(raw.gid, "gid", rest_pax)
  {
    path: raw.path,
    entry_type,
    typeflag: raw.typeflag,
    size: effective_size,
    mode: raw.mode,
    uid,
    gid,
    uname: raw.uname,
    gname: raw.gname,
    mtime_secs: raw.mtime_secs,
    link_target,
    pax: rest_pax,
  }
}

///|
fn TarStreamDecoder::next_header(
  self : TarStreamDecoder,
) -> TarAdvance[TarHeader] raise TarError {
  self.generation += 1
  self.skip += self.remaining + self.pad
  self.remaining = 0L
  self.pad = 0L
  while true {
    if self.finished {
      return self.finish()
    }
    while self.skip > 0L {
      if self.queue.length == 0 {
        return self.need_input()
      }
      let want = if self.skip > 65536L { 65536 } else { self.skip.to_int() }
      let skipped = self.queue.take_some(want)
      self.skip -= skipped.length().to_int64()
    }
    if self.has_meta {
      let total = self.meta_size + tar_padding_len(self.meta_size)
      if self.queue.length.to_int64() < total {
        return self.need_input()
      }
      let raw_meta = self.queue.take(total.to_int())
      let meta_view = raw_meta[:self.meta_size.to_int()]
      let tf = self.meta_typeflag
      self.has_meta = false
      if tf == b'x' {
        self.pending_pax = Some(tar_parse_pax_records(meta_view))
      } else if tf == b'g' {
        self.add_global(tar_parse_pax_records(meta_view))
      } else if tf == b'L' {
        self.gnu_long_name = Some(
          tar_read_cstr(meta_view, 0, meta_view.length()),
        )
      } else if tf == b'K' {
        self.gnu_long_link = Some(
          tar_read_cstr(meta_view, 0, meta_view.length()),
        )
      }
      continue
    }
    if self.queue.length < 512 {
      if self.queue.length == 0 && self.ended {
        return self.finish()
      }
      return self.need_input()
    }
    let block = self.queue.take(512)
    if tar_is_zero_block(block) {
      if self.zero_block {
        return self.finish()
      }
      self.zero_block = true
      continue
    }
    if self.zero_block {
      raise TarError(
        kind=InvalidHeader,
        message="Non-zero block after an end-of-archive block",
      )
    }
    let raw = tar_parse_raw_header(block)
    if raw.typeflag == b'x' ||
      raw.typeflag == b'g' ||
      raw.typeflag == b'L' ||
      raw.typeflag == b'K' {
      if raw.size < 0L || raw.size > 1048576L {
        raise TarError(
          kind=InvalidHeader,
          message="Extended TAR header of \{raw.size} bytes exceeds limit",
        )
      }
      self.has_meta = true
      self.meta_typeflag = raw.typeflag
      self.meta_size = raw.size
      continue
    }
    if raw.typeflag == b'S' {
      raise TarError(
        kind=Unsupported,
        message="GNU sparse files are not supported",
      )
    }
    let header = self.build_header(raw)
    self.remaining = header.size
    self.pad = tar_padding_len(header.size)
    return Item(header)
  }
  Eof
}

///|
fn TarStreamDecoder::read_body(
  self : TarStreamDecoder,
  gen : Int32,
) -> TarAdvance[Array[Bytes]] raise TarError {
  if gen != self.generation {
    raise TarError(
      kind=BodyConsumed,
      message=if self.closed {
        "TAR entry body read after the archive stream ended"
      } else {
        "TAR entry body read after moving to the next entry"
      },
    )
  }
  if self.remaining == 0L {
    return Eof
  }
  if self.queue.length == 0 {
    return self.need_input()
  }
  let out : Array[Bytes] = []
  while self.remaining > 0L && self.queue.length > 0 {
    let want = if self.remaining > 65536L {
      65536
    } else {
      self.remaining.to_int()
    }
    let chunk = self.queue.take_some(want)
    self.remaining -= chunk.length().to_int64()
    out.push(chunk)
  }
  Item(out)
}

///|
/// Synchronously encode in-memory `TarEntry` values into a POSIX UStar / PAX TAR byte archive.
pub fn Tar::encode_bytes(entries : ArrayView[TarEntry]) -> Bytes raise TarError {
  let buf = Buffer()
  for entry in entries {
    tar_encode_header_blocks(buf, entry.header)
    match entry.content {
      Some(bytes) => {
        if bytes.length().to_int64() != entry.header.size {
          raise TarError(
            kind=SizeMismatch,
            message="TAR entry '\{entry.header.path}' size mismatch: header \{entry.header.size}, body \{bytes.length()}",
          )
        }
        buf.write_bytesview(bytes)
        tar_write_padding(buf, entry.header.size)
      }
      None =>
        if entry.header.size != 0L {
          raise TarError(
            kind=Unsupported,
            message="Tar::encode_bytes requires in-memory content; use Tar::encode for streamed entries",
          )
        }
    }
  }
  // End-of-archive marker: two 512-byte zero blocks.
  for _ in 0..<1024 {
    buf.write_byte(b'\x00')
  }
  buf.to_bytes()
}

///|
/// Synchronously decode a POSIX UStar / PAX / GNU TAR archive byte slice into `TarEntry` values.
pub fn Tar::decode_bytes(bytes : BytesView) -> Array[TarEntry] raise TarError {
  let entries : Array[TarEntry] = []
  let decoder = TarStreamDecoder::new()
  decoder.push(bytes.to_owned())
  decoder.end()
  while true {
    match decoder.next_header() {
      Item(header) => {
        if header.size < 0L {
          raise TarError(
            kind=InvalidHeader,
            message="Negative TAR entry size for '\{header.path}'",
          )
        }
        if header.size > decoder.queue.length.to_int64() {
          raise TarError(
            kind=Truncated,
            message="Truncated TAR entry body for '\{header.path}'",
          )
        }
        let gen = decoder.generation
        let init_cap = if header.size > 65536L {
          65536
        } else {
          header.size.to_int()
        }
        let body_buf = Buffer(capacity=init_cap)
        while true {
          match decoder.read_body(gen) {
            Item(chunks) =>
              for chunk in chunks {
                body_buf.write_bytesview(chunk)
              }
            Eof => break
            NeedInput =>
              raise TarError(
                kind=Truncated,
                message="Truncated TAR entry body for '\{header.path}'",
              )
          }
        }
        let owned_body = body_buf.to_bytes()
        let body_stream = if owned_body.length() == 0 {
          @Stream.Stream::empty()
        } else {
          @Stream.Stream::succeed(owned_body)
        }
        entries.push({ header, content: Some(owned_body), body: body_stream, })
      }
      Eof => break
      NeedInput =>
        raise TarError(kind=Truncated, message="Truncated TAR archive")
    }
  }
  entries
}

///|
/// Create a streaming `Channel` that encodes `TarEntry` values (in-memory or streamed) into TAR archive bytes.
///
/// With `omit_end_of_archive=true` the two zero blocks that close an archive
/// are not written, so the output can be continued or concatenated with
/// another archive (Effect `Tar.encode({ omitEndOfArchive })`).
pub fn Tar::encode(
  omit_end_of_archive~ : Bool = false,
) -> @Stream.Channel[Bytes, TarEntry, TarError, TarError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let mut finished = false
    async fn() -> @Stream.ChannelStep[Bytes, TarError, Unit] noraise {
      if finished {
        return Done(())
      }
      match upstream.next() {
        Emit(entries) => {
          let buf = Buffer()
          for entry in entries {
            let _ = tar_encode_header_blocks(buf, entry.header) catch {
              err => {
                finished = true
                return Halt(@Concurrent.Cause::fail(err))
              }
            }
            match entry.content {
              Some(bytes) => {
                if bytes.length().to_int64() != entry.header.size {
                  finished = true
                  return Halt(
                    @Concurrent.Cause::fail(
                      TarError(
                        kind=SizeMismatch,
                        message="TAR entry '\{entry.header.path}' size mismatch",
                      ),
                    ),
                  )
                }
                buf.write_bytesview(bytes)
                tar_write_padding(buf, entry.header.size)
              }
              None =>
                match entry.body.mk_bytes() {
                  Success(bytes) => {
                    if bytes.length().to_int64() != entry.header.size {
                      finished = true
                      return Halt(
                        @Concurrent.Cause::fail(
                          TarError(
                            kind=SizeMismatch,
                            message="TAR streamed entry '\{entry.header.path}' produced \{bytes.length()} bytes, expected \{entry.header.size}",
                          ),
                        ),
                      )
                    }
                    buf.write_bytesview(bytes)
                    tar_write_padding(buf, entry.header.size)
                  }
                  other => {
                    finished = true
                    return Halt(other.to_cause())
                  }
                }
            }
          }
          Emit([buf.to_bytes()])
        }
        Done(_) => {
          finished = true
          if omit_end_of_archive {
            return Done(())
          }
          let eof = FixedArray::make(1024, b'\x00')
          Emit([Bytes::from_array(eof)])
        }
        Halt(cause) => {
          finished = true
          Halt(cause)
        }
      }
    }
  })
}

///|
/// Create a streaming `Channel` that decodes TAR archive byte chunks into `TarEntry` values.
pub fn Tar::decode() -> @Stream.Channel[
  TarEntry,
  Bytes,
  TarError,
  TarError,
  Unit,
  Unit,
] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let decoder = TarStreamDecoder::new()
    let mut upstream_halt : @Concurrent.Cause[TarError]? = None
    let pull_upstream = async fn() -> @Concurrent.Cause[TarError]? noraise {
      match upstream_halt {
        Some(cause) => return Some(cause)
        None => ()
      }
      if decoder.ended {
        return None
      }
      match upstream.next() {
        Emit(chunks) => {
          for b in chunks {
            decoder.push(b)
          }
          None
        }
        Done(_) => {
          decoder.end()
          None
        }
        Halt(cause) => {
          upstream_halt = Some(cause)
          decoder.close()
          Some(cause)
        }
      }
    }
    let make_body = fn(gen : Int32) -> @Stream.Stream[Bytes, TarError] {
      @Stream.Stream::from_pull(fn(_s, _g) {
        @Stream.Pull::new(async fn() -> @Stream.PullStep[Bytes, TarError] {
          while true {
            let step = decoder.read_body(gen) catch {
              err => return Halt(@Concurrent.Cause::fail(err))
            }
            match step {
              Item(chunks) => return Emit(chunks)
              Eof => return End
              NeedInput =>
                match pull_upstream() {
                  Some(cause) => return Halt(cause)
                  None => ()
                }
            }
          }
          End
        })
      })
    }
    async fn() -> @Stream.ChannelStep[TarEntry, TarError, Unit] noraise {
      match upstream_halt {
        Some(cause) => return Halt(cause)
        None => ()
      }
      if decoder.closed {
        return Done(())
      }
      while true {
        let step = decoder.next_header() catch {
          err => {
            decoder.close()
            return Halt(@Concurrent.Cause::fail(err))
          }
        }
        match step {
          Item(header) => {
            let gen = decoder.generation
            let content : Bytes? = if header.size <= 65536L &&
              decoder.queue.length.to_int64() >= header.size {
              Some(decoder.queue.peek(header.size.to_int()))
            } else {
              None
            }
            return Emit([{ header, content, body: make_body(gen), }])
          }
          Eof => {
            decoder.close()
            return Done(())
          }
          NeedInput =>
            match pull_upstream() {
              Some(cause) => return Halt(cause)
              None => ()
            }
        }
      }
      Done(())
    }
  })
}
