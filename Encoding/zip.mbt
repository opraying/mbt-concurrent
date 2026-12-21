/// - **Overlay**: raii-async — ZIP archive encoder, decoder, and streaming channels wrapping `moonbitlang/core/archive/zip`.

///|
/// Category of a ZIP archive error.
#derive(Eq, @debug.Debug)
pub(all) enum ZipErrorKind {
  InvalidHeader
  InvalidData
  Truncated
  Checksum
  SizeMismatch
  Unsupported
  LimitExceeded
  BodyConsumed
}

///|
pub impl Show for ZipErrorKind with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend ZipErrorKind with Show::{output}

///|
/// Error raised when encoding or decoding a ZIP archive fails.
#derive(Eq, @debug.Debug)
pub(all) suberror ZipError {
  ZipError(kind~ : ZipErrorKind, message~ : String)
}

///|
/// Return the `ZipErrorKind` of `self`.
pub fn ZipError::kind(self : ZipError) -> ZipErrorKind {
  match self {
    ZipError(kind~, ..) => kind
  }
}

///|
/// Return the diagnostic message of `self`.
pub fn ZipError::message(self : ZipError) -> String {
  match self {
    ZipError(message~, ..) => message
  }
}

///|
/// Render `self` as a formatted diagnostic string.
pub fn ZipError::to_string(self : ZipError) -> String {
  match self {
    ZipError(kind~, message~) => "ZipError(\{kind}): \{message}"
  }
}

///|
pub impl Show for ZipError with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub extend ZipError with Show::{output}

///|
/// Kind of object described by a ZIP entry.
#derive(Eq, @debug.Debug)
pub(all) enum ZipEntryType {
  File
  Directory
}

///|
pub impl Show for ZipEntryType with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend ZipEntryType with Show::{output}

///|
/// Compression method of a ZIP archive entry.
#derive(Eq, @debug.Debug)
pub(all) enum ZipMethod {
  Store
  Deflate
}

///|
pub impl Show for ZipMethod with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend ZipMethod with Show::{output}

///|
/// Metadata header for a ZIP archive entry.
#derive(Eq, @debug.Debug)
pub(all) struct ZipHeader {
  path : String
  entry_type : ZipEntryType
  zip_method : ZipMethod
  size : Int64?
  crc32 : UInt32?
}

///|
pub impl Show for ZipHeader with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend ZipHeader with Show::{output}

///|
/// A ZIP archive entry holding metadata alongside either in-memory `content` or a streaming `body`.
pub(all) struct ZipEntry {
  header : ZipHeader
  content : Bytes?
  body : @Stream.Stream[Bytes, ZipError]
}

///|
/// Namespace for ZIP archive constructors and streaming/synchronous codecs over `moonbitlang/core/archive/zip`.
pub(all) struct Zip {}

///|
fn to_core_compression(m : ZipMethod) -> @zip.Compression {
  match m {
    Store => @zip.Compression::Store
    Deflate => @zip.Compression::Deflate
  }
}

///|
fn from_core_compression(c : @zip.Compression) -> ZipMethod {
  match c {
    Store => Store
    Deflate => Deflate
  }
}

///|
fn map_core_zip_error(err : @zip.ZipError) -> ZipError {
  match err {
    @zip.ZipError(kind, msg) => {
      let mapped : ZipErrorKind = match kind {
        Truncated => Truncated
        InvalidSignature
        | MissingEndOfCentral
        | InvalidUtf8
        | InvalidArgument
        | InvalidState => InvalidHeader
        UnsupportedCompression(_) | UnsupportedFeature => Unsupported
        InvalidDeflate | InvalidRead(..) | InvalidEntryIndex(_) => InvalidData
        SizeMismatch => SizeMismatch
        ChecksumMismatch => Checksum
        LimitExceeded(..) | Cancelled => LimitExceeded
      }
      ZipError(kind=mapped, message=msg)
    }
  }
}

///|
/// Map an error raised by the core streaming `Writer` to a `ZipError`,
/// keeping the specific kind of core ZIP errors.
fn zip_writer_error(err : Error) -> ZipError {
  match err {
    @zip.ZipError(_) as e => map_core_zip_error(e)
    _ => ZipError(kind=InvalidData, message="\{err}")
  }
}

///|
/// Create a file `ZipEntry` from in-memory bytes.
pub fn Zip::file(
  path : String,
  content : BytesView,
  zip_method~ : ZipMethod = Deflate,
) -> ZipEntry {
  let owned = content.to_owned()
  let header : ZipHeader = {
    path,
    entry_type: File,
    zip_method,
    size: Some(owned.length().to_int64()),
    crc32: None,
  }
  let body = if owned.length() == 0 {
    @Stream.Stream::empty()
  } else {
    @Stream.Stream::succeed(owned)
  }
  { header, content: Some(owned), body, }
}

///|
/// Create a file `ZipEntry` from UTF-8 text.
pub fn Zip::file_string(
  path : String,
  content : StringView,
  zip_method~ : ZipMethod = Deflate,
) -> ZipEntry {
  Zip::file(path, @utf8.encode(content), zip_method~)
}

///|
/// Create a file `ZipEntry` whose uncompressed bytes are streamed from `body`.
pub fn Zip::file_stream(
  path : String,
  body : @Stream.Stream[Bytes, ZipError],
  zip_method~ : ZipMethod = Deflate,
  size? : Int64,
) -> ZipEntry {
  let header : ZipHeader = {
    path,
    entry_type: File,
    zip_method,
    size,
    crc32: None,
  }
  { header, content: None, body, }
}

///|
/// Create a directory `ZipEntry` (ensuring non-empty paths end with `/`).
pub fn Zip::directory(path : String) -> ZipEntry {
  let norm = if path.is_empty() || path.has_suffix("/") {
    path
  } else {
    path + "/"
  }
  let header : ZipHeader = {
    path: norm,
    entry_type: Directory,
    zip_method: Store,
    size: Some(0L),
    crc32: None,
  }
  { header, content: Some(b""), body: @Stream.Stream::empty(), }
}

///|
/// Synchronously encode in-memory `ZipEntry` values into ZIP archive bytes via `moonbitlang/core/archive/zip`.
pub fn Zip::encode_bytes(
  entries : ArrayView[ZipEntry],
  level~ : Int32 = 6,
) -> Bytes raise ZipError {
  let archive = @zip.Archive::Archive()
  for entry in entries {
    if entry.header.path.is_empty() {
      raise ZipError(
        kind=InvalidHeader,
        message="ZIP entry path cannot be empty",
      )
    }
    match entry.content {
      Some(bytes) => {
        match entry.header.size {
          Some(expected) =>
            if bytes.length().to_int64() != expected {
              raise ZipError(
                kind=SizeMismatch,
                message="ZIP entry '\{entry.header.path}' size mismatch",
              )
            }
          None => ()
        }
        archive.insert(
          entry.header.path,
          bytes,
          compression=to_core_compression(entry.header.zip_method),
        )
      }
      None =>
        raise ZipError(
          kind=Unsupported,
          message="Zip::encode_bytes requires in-memory content; use Zip::encode for streamed entries",
        )
    }
  }
  @zip.write(archive, level~) catch {
    err => raise map_core_zip_error(err)
  }
}

///|
/// Default `max_entries` of `Zip::decode_bytes` and `Zip::decode`.
pub const ZIP_DEFAULT_MAX_ENTRIES : Int32 = 65_535

///|
/// Default byte limit (256 MiB) of `Zip::decode_bytes` and `Zip::decode`
/// for one entry's uncompressed size, the total uncompressed size and (for
/// `Zip::decode`) the buffered archive, so a small ZIP bomb cannot inflate
/// into gigabytes of memory.
pub const ZIP_DEFAULT_MAX_SIZE : Int32 = 268_435_456

///|
/// Synchronously decode ZIP archive bytes via `moonbitlang/core/archive/zip` into `ZipEntry` values.
///
/// CRC-32 and sizes are verified. Limits guard against ZIP bombs:
/// `max_entries` (default `ZIP_DEFAULT_MAX_ENTRIES`) caps the number of
/// entries, `max_entry_size` the uncompressed size of one entry and
/// `max_total_size` the total uncompressed size (both default to
/// `ZIP_DEFAULT_MAX_SIZE`, 256 MiB). Declared sizes are checked before any
/// data is inflated; exceeding a limit raises `ZipErrorKind::LimitExceeded`.
pub fn Zip::decode_bytes(
  bytes : BytesView,
  max_entries~ : Int32 = ZIP_DEFAULT_MAX_ENTRIES,
  max_entry_size~ : Int32 = ZIP_DEFAULT_MAX_SIZE,
  max_total_size~ : Int32 = ZIP_DEFAULT_MAX_SIZE,
) -> Array[ZipEntry] raise ZipError {
  let limits = @zip.ReadLimits(
    max_entries~,
    max_entry_uncompressed_bytes=max_entry_size,
    max_total_uncompressed_bytes=max_total_size,
  )
  let archive = @zip.read_all(bytes, limits~) catch {
    err => raise map_core_zip_error(err)
  }
  let out : Array[ZipEntry] = []
  for entry in archive.entries() {
    let path = entry.name()
    let data = entry.data().to_owned()
    let entry_type : ZipEntryType = if path.has_suffix("/") &&
      data.length() == 0 {
      Directory
    } else {
      File
    }
    let header : ZipHeader = {
      path,
      entry_type,
      zip_method: from_core_compression(entry.compression()),
      size: Some(data.length().to_int64()),
      crc32: Some(entry.crc32()),
    }
    let body = if data.length() == 0 {
      @Stream.Stream::empty()
    } else {
      @Stream.Stream::succeed(data)
    }
    out.push({ header, content: Some(data), body, })
  }
  out
}

///|
/// Create a streaming `Channel` that encodes `ZipEntry` values (in-memory or streamed) into ZIP archive bytes.
pub fn Zip::encode(
  level~ : Int32 = 6,
) -> @Stream.Channel[Bytes, ZipEntry, ZipError, ZipError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let pending = Buffer()
    let writer = @zip.Writer::Writer(
      fn(chunk) { pending.write_bytesview(chunk) },
      level~,
    )
    let mut finished = false
    async fn() -> @Stream.ChannelStep[Bytes, ZipError, Unit] noraise {
      if finished {
        return Done(())
      }
      match upstream.next() {
        Emit(entries) => {
          for entry in entries {
            if entry.header.path.is_empty() {
              finished = true
              return Halt(
                @Concurrent.Cause::fail(
                  ZipError(
                    kind=InvalidHeader,
                    message="ZIP entry path cannot be empty",
                  ),
                ),
              )
            }
            let comp = to_core_compression(entry.header.zip_method)
            match entry.content {
              Some(bytes) => {
                match entry.header.size {
                  Some(expected) =>
                    if bytes.length().to_int64() != expected {
                      finished = true
                      return Halt(
                        @Concurrent.Cause::fail(
                          ZipError(
                            kind=SizeMismatch,
                            message="ZIP entry '\{entry.header.path}' size mismatch",
                          ),
                        ),
                      )
                    }
                  None => ()
                }
                let _ = writer.insert(
                  entry.header.path,
                  bytes,
                  compression=comp,
                ) catch {
                  err => {
                    finished = true
                    return Halt(@Concurrent.Cause::fail(zip_writer_error(err)))
                  }
                }
              }
              None =>
                match entry.body.mk_bytes() {
                  Success(bytes) => {
                    match entry.header.size {
                      Some(expected) =>
                        if bytes.length().to_int64() != expected {
                          finished = true
                          return Halt(
                            @Concurrent.Cause::fail(
                              ZipError(
                                kind=SizeMismatch,
                                message="ZIP streamed entry '\{entry.header.path}' produced \{bytes.length()} bytes, expected \{expected}",
                              ),
                            ),
                          )
                        }
                      None => ()
                    }
                    let _ = writer.insert(
                      entry.header.path,
                      bytes,
                      compression=comp,
                    ) catch {
                      err => {
                        finished = true
                        return Halt(
                          @Concurrent.Cause::fail(zip_writer_error(err)),
                        )
                      }
                    }
                  }
                  other => {
                    finished = true
                    return Halt(other.to_cause())
                  }
                }
            }
          }
          let out = pending.to_bytes()
          pending.reset()
          if out.length() > 0 {
            Emit([out])
          } else {
            Emit([])
          }
        }
        Done(_) => {
          finished = true
          let _ = writer.finish() catch {
            err => return Halt(@Concurrent.Cause::fail(zip_writer_error(err)))
          }
          let tail = pending.to_bytes()
          pending.reset()
          if tail.length() > 0 {
            Emit([tail])
          } else {
            Done(())
          }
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
/// Create a streaming `Channel` that decodes ZIP archive byte chunks into `ZipEntry` values.
///
/// The central directory sits at the end of a ZIP file, so the whole archive
/// is buffered until the input ends: `max_archive_size` (default
/// `ZIP_DEFAULT_MAX_SIZE`, 256 MiB) fails the channel with
/// `ZipErrorKind::LimitExceeded` as soon as more is buffered. The other
/// limits are those of `Zip::decode_bytes`.
pub fn Zip::decode(
  max_archive_size~ : Int32 = ZIP_DEFAULT_MAX_SIZE,
  max_entries~ : Int32 = ZIP_DEFAULT_MAX_ENTRIES,
  max_entry_size~ : Int32 = ZIP_DEFAULT_MAX_SIZE,
  max_total_size~ : Int32 = ZIP_DEFAULT_MAX_SIZE,
) -> @Stream.Channel[ZipEntry, Bytes, ZipError, ZipError, Unit, Unit] {
  @Stream.Channel::from_pull(fn(_scope, _group, upstream) {
    let acc = Buffer()
    let mut done = false
    async fn() -> @Stream.ChannelStep[ZipEntry, ZipError, Unit] noraise {
      if done {
        return Done(())
      }
      while true {
        match upstream.next() {
          Emit(chunks) =>
            for b in chunks {
              acc.write_bytesview(b)
              if acc.length() > max_archive_size {
                done = true
                return Halt(
                  @Concurrent.Cause::fail(
                    ZipError(
                      kind=LimitExceeded,
                      message="ZIP archive exceeded max_archive_size of \{max_archive_size} bytes",
                    ),
                  ),
                )
              }
            }
          Done(_) => {
            done = true
            let entries = Zip::decode_bytes(
              acc.to_bytes(),
              max_entries~,
              max_entry_size~,
              max_total_size~,
            ) catch {
              err => return Halt(@Concurrent.Cause::fail(err))
            }
            if entries.is_empty() {
              return Done(())
            }
            return Emit(entries)
          }
          Halt(cause) => {
            done = true
            return Halt(cause)
          }
        }
      }
      Done(())
    }
  })
}
