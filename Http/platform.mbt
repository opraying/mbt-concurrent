/// - **Overlay**: raii-async — Platform-specific HTTP file streaming and compression service (Effect HttpPlatform).

///|
/// Supported HTTP content-coding algorithms (`gzip` and `deflate`)
/// (Effect HttpPlatform.CompressionAlgorithm).
#derive(Eq, @debug.Debug)
pub(all) enum CompressionAlgorithm {
  /// Gzip (RFC 1952).
  Gzip
  /// Zlib-wrapped deflate (RFC 1950).
  Deflate
}

///|
/// HTTP header token name for this compression algorithm (`"gzip"` or `"deflate"`).
pub fn CompressionAlgorithm::as_str(self : CompressionAlgorithm) -> String {
  match self {
    Gzip => "gzip"
    Deflate => "deflate"
  }
}

///|
pub impl Show for CompressionAlgorithm with fn output(self, logger) {
  logger.write_string(self.as_str())
}

///|
/// Parse an HTTP content-coding token (`"gzip"` or `"deflate"`, case-insensitive).
pub fn CompressionAlgorithm::parse(token : String) -> CompressionAlgorithm? {
  match trim_str(token).to_lower() {
    "gzip" | "x-gzip" => Some(Gzip)
    "deflate" => Some(Deflate)
    _ => None
  }
}

///|
fn compress_bytes(bytes : Bytes, algorithm : CompressionAlgorithm) -> Bytes {
  match algorithm {
    Gzip => @gzip.compress(bytes[:])
    Deflate => @zlib.compress(bytes[:])
  }
}

///|
fn decompress_bytes(
  bytes : Bytes,
  algorithm : CompressionAlgorithm,
  max_output_bytes : Int32,
) -> Result[Bytes, (Bool, String)] {
  match algorithm {
    Gzip => {
      let out = @gzip.decompress(bytes[:], max_output_bytes~) catch {
        @gzip.GzipError::GzipError(kind, msg) =>
          return Err(
            (kind is @gzip.GzipErrorKind::OutputLimitExceeded(..), msg),
          )
      }
      if out.length() > max_output_bytes {
        return Err((true, "decompressed body exceeds max_decompressed_size"))
      }
      Ok(out)
    }
    Deflate => {
      let out = @zlib.decompress(bytes[:], max_output_bytes~) catch {
        @zlib.ZlibError::ZlibError(kind, msg) => {
          if kind is @zlib.ZlibErrorKind::OutputLimitExceeded(..) {
            return Err((true, msg))
          }
          // Fall back to raw deflate for non-standard clients.
          let raw = @flate.inflate_exact(bytes[:], max_output_bytes~) catch {
            @flate.InflateError::InflateError(fkind, fmsg) =>
              return Err(
                (
                  fkind is @flate.InflateErrorKind::OutputLimitExceeded(..),
                  fmsg,
                ),
              )
          }
          if raw.length() > max_output_bytes {
            return Err(
              (true, "decompressed body exceeds max_decompressed_size"),
            )
          }
          return Ok(raw)
        }
      }
      if out.length() > max_output_bytes {
        return Err((true, "decompressed body exceeds max_decompressed_size"))
      }
      Ok(out)
    }
  }
}

///|
/// Platform service for file-backed HTTP responses over `@Platform.FileSystem`,
/// `Mime`, and `Etag` (Effect HttpPlatform).
pub struct HttpPlatform {
  priv fs : @Platform.FileSystem
  priv etag_gen : EtagGenerator
}

///|
/// Construct an `HttpPlatform` backed by `fs` and an optional `EtagGenerator`
/// (defaults to weak metadata ETags) (Effect HttpPlatform.make).
pub fn HttpPlatform::make(
  fs : @Platform.FileSystem,
  etag_generator? : EtagGenerator,
) -> HttpPlatform {
  { fs, etag_gen: etag_generator.unwrap_or(Etag::weak_generator()), }
}

///|
let http_platform_tag : @Layer.ServiceTag[HttpPlatform] = @Layer.ServiceTag::new(
  "opraying/concurrent/Http/HttpPlatform",
)

///|
/// Service tag under which `HttpPlatform` is registered in a `@Layer.Context`.
pub fn HttpPlatform::tag() -> @Layer.ServiceTag[HttpPlatform] {
  http_platform_tag
}

///|
/// Layer providing `HttpPlatform`, resolving `@Platform.FileSystem` and
/// `EtagGenerator` from the build context when not explicitly supplied
/// (Effect HttpPlatform.layer).
pub fn[E] HttpPlatform::layer(
  fs? : @Platform.FileSystem,
  etag_generator? : EtagGenerator,
) -> @Layer.Layer[E] {
  @Layer.Layer::sync_outcome(http_platform_tag, ctx => {
    let resolved_fs = match fs {
      Some(f) => f
      None =>
        ctx
        .get(@Platform.FileSystem::tag())
        .unwrap_or(@Platform.FileSystem::live())
    }
    let resolved_etag = match etag_generator {
      Some(g) => g
      None => ctx.get(EtagGenerator::tag()).unwrap_or(Etag::weak_generator())
    }
    Success(HttpPlatform::make(resolved_fs, etag_generator=resolved_etag))
  })
}

///|
/// Stream a file as an `HttpServerResponse` with `ETag`, `Last-Modified`,
/// inferred `Content-Type`, and `Content-Length` headers, supporting optional
/// byte ranges (`offset` and `bytes_to_read`) (Effect HttpPlatform.fileResponse).
pub async fn HttpPlatform::file_response(
  self : HttpPlatform,
  path : String,
  status~ : Int32 = 200,
  status_text? : String,
  headers? : Headers,
  content_type? : String,
  offset? : Int64,
  bytes_to_read? : Int64,
  chunk_size? : Int32,
) -> @Concurrent.Outcome[HttpServerResponse, @Platform.PlatformError] noraise {
  if offset is Some(o) && o < 0L {
    return Failure(
      @Platform.PlatformError::bad_argument(
        module_name="HttpPlatform",
        method_name="file_response",
        description="Invalid negative offset: \{o}",
      ),
    )
  }
  if bytes_to_read is Some(n) && n < 0L {
    return Failure(
      @Platform.PlatformError::bad_argument(
        module_name="HttpPlatform",
        method_name="file_response",
        description="Invalid negative bytes_to_read: \{n}",
      ),
    )
  }
  let info = match self.fs.stat(path) {
    Success(i) => i
    Failure(e) => return Failure(e)
    FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  let etag = self.etag_gen.from_file_info(info)
  let raw_offset = offset.unwrap_or(0L)
  let clamped_offset = if raw_offset > info.size {
    info.size
  } else {
    raw_offset
  }
  let available = info.size - clamped_offset
  let content_length = match bytes_to_read {
    None => available
    Some(n) => if n > available { available } else { n }
  }
  let mut hdrs = headers.unwrap_or(Headers::empty())
  let resolved_ct = match content_type {
    Some(ct) => ct
    None =>
      match hdrs.get("content-type") {
        Some(ct) => ct
        None => Mime::get_type(path).unwrap_or("application/octet-stream")
      }
  }
  hdrs = hdrs
    .set("etag", etag.to_string())
    .set("content-type", resolved_ct)
    .set("content-length", content_length.to_string())
  if info.mtime is Some(mtime_ms) {
    hdrs = hdrs.set("last-modified", Headers::format_http_date(mtime_ms))
  }
  let stream : @Stream.Stream[Bytes, HttpBodyError] = if content_length == 0L {
    @Stream.Stream::empty()
  } else {
    self.fs
    .stream(
      path,
      chunk_size?,
      offset=clamped_offset,
      bytes_to_read=content_length,
    )
    .map_error(err => StreamError(err.to_string()))
  }
  let resp = HttpServerResponse::stream(
    stream,
    status~,
    headers=hdrs,
    content_type=resolved_ct,
    content_length~,
  )
  let resp = match status_text {
    Some(st) => resp.set_status(status, status_text=st)
    None => resp
  }
  Success(resp)
}
