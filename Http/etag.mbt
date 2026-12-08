/// - **Overlay**: builder-values — HTTP ETag values (Weak/Strong) and metadata/content generator layers (Effect Etag).

///|
/// An HTTP entity tag, either weak (`W/"..."`) or strong (`"..."`) (Effect Etag).
#derive(Eq, @debug.Debug)
pub(all) enum Etag {
  /// Weak entity tag (semantic equivalence).
  Weak(String)
  /// Strong entity tag (byte-for-byte identity).
  Strong(String)
}

///|
fn uint64_to_hex(n : UInt64) -> String {
  if n == 0UL {
    return "0"
  }
  let digits = "0123456789abcdef".to_array()
  let rev : Array[Char] = []
  let mut v = n
  while v > 0UL {
    rev.push(digits[(v % 16UL).to_int()])
    v = v / 16UL
  }
  let sb = StringBuilder()
  for i = rev.length() - 1; i >= 0; i = i - 1 {
    sb.write_char(rev[i])
  }
  sb.to_string()
}

///|
fn int64_to_hex(n : Int64) -> String {
  if n < 0L {
    "-\{uint64_to_hex((-n).reinterpret_as_uint64())}"
  } else {
    uint64_to_hex(n.reinterpret_as_uint64())
  }
}

///|
fn fnv1a_64(bytes : BytesView) -> UInt64 {
  let mut hash = 14695981039346656037UL
  for b in bytes {
    hash = hash ^ b.to_int().to_uint64()
    hash = hash * 1099511628211UL
  }
  hash
}

///|
/// Format an ETag as an HTTP header value, including surrounding quotes and the
/// `W/` prefix for weak tags (Effect Etag.toString).
pub fn Etag::to_string(self : Etag) -> String {
  match self {
    Weak(value) => "W/\"\{value}\""
    Strong(value) => "\"\{value}\""
  }
}

///|
pub impl Show for Etag with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Derive an ETag from filesystem metadata (size and modification time).
pub fn Etag::from_file_info(
  info : @Platform.FileInfo,
  weak~ : Bool = false,
) -> Etag {
  let mtime = match info.mtime {
    Some(ms) => int64_to_hex(ms)
    None => "0"
  }
  let value = "\{int64_to_hex(info.size)}-\{mtime}"
  if weak {
    Weak(value)
  } else {
    Strong(value)
  }
}

///|
/// Derive a deterministic content-based ETag from raw bytes.
pub fn Etag::from_bytes(bytes : BytesView, weak~ : Bool = false) -> Etag {
  let value = "\{int64_to_hex(bytes.length().to_int64())}-\{uint64_to_hex(fnv1a_64(bytes))}"
  if weak {
    Weak(value)
  } else {
    Strong(value)
  }
}

///|
/// Derive an ETag from Web `File`-like metadata (`size` and `lastModified`
/// milliseconds), matching Effect `Etag.Generator.fromFileWeb`.
pub fn Etag::from_file_web(
  size~ : Int64,
  last_modified~ : Int64,
  weak~ : Bool = false,
) -> Etag {
  let value = "\{int64_to_hex(size)}-\{int64_to_hex(last_modified)}"
  if weak {
    Weak(value)
  } else {
    Strong(value)
  }
}

///|
/// Service that generates ETags from file metadata, Web File metadata, or bytes
/// (Effect Etag.Generator).
pub struct EtagGenerator {
  priv from_file_info_fn : (@Platform.FileInfo) -> Etag
  priv from_file_web_fn : (Int64, Int64) -> Etag
  priv from_bytes_fn : (BytesView) -> Etag
}

///|
/// Construct a custom EtagGenerator service.
pub fn EtagGenerator::make(
  from_file_info~ : (@Platform.FileInfo) -> Etag,
  from_file_web~ : (Int64, Int64) -> Etag = (size, last_modified) => {
    Etag::from_file_web(size~, last_modified~)
  },
  from_bytes~ : (BytesView) -> Etag = bytes => Etag::from_bytes(bytes),
) -> EtagGenerator {
  {
    from_file_info_fn: from_file_info,
    from_file_web_fn: from_file_web,
    from_bytes_fn: from_bytes,
  }
}

///|
/// Generate an ETag from file metadata.
pub fn EtagGenerator::from_file_info(
  self : EtagGenerator,
  info : @Platform.FileInfo,
) -> Etag {
  (self.from_file_info_fn)(info)
}

///|
/// Generate an ETag from Web `File`-like metadata (Effect `Generator.fromFileWeb`).
pub fn EtagGenerator::from_file_web(
  self : EtagGenerator,
  size~ : Int64,
  last_modified~ : Int64,
) -> Etag {
  (self.from_file_web_fn)(size, last_modified)
}

///|
/// Generate an ETag from raw bytes.
pub fn EtagGenerator::from_bytes(
  self : EtagGenerator,
  bytes : BytesView,
) -> Etag {
  (self.from_bytes_fn)(bytes)
}

///|
let etag_generator_tag : @Layer.ServiceTag[EtagGenerator] = @Layer.ServiceTag::new(
  "opraying/concurrent/Http/EtagGenerator",
)

///|
/// Service tag under which EtagGenerator is registered in a @Layer.Context.
pub fn EtagGenerator::tag() -> @Layer.ServiceTag[EtagGenerator] {
  etag_generator_tag
}

///|
/// Generator that produces strong ETags from file metadata and bytes.
pub fn Etag::strong_generator() -> EtagGenerator {
  EtagGenerator::make(
    from_file_info=info => Etag::from_file_info(info, weak=false),
    from_file_web=(size, last_modified) => {
      Etag::from_file_web(size~, last_modified~, weak=false)
    },
    from_bytes=bytes => Etag::from_bytes(bytes, weak=false),
  )
}

///|
/// Generator that produces weak ETags from file metadata and bytes.
pub fn Etag::weak_generator() -> EtagGenerator {
  EtagGenerator::make(
    from_file_info=info => Etag::from_file_info(info, weak=true),
    from_file_web=(size, last_modified) => {
      Etag::from_file_web(size~, last_modified~, weak=true)
    },
    from_bytes=bytes => Etag::from_bytes(bytes, weak=true),
  )
}

///|
/// Layer providing a strong metadata-based EtagGenerator (Effect Etag.layer).
pub fn[E] Etag::layer() -> @Layer.Layer[E] {
  @Layer.Layer::succeed(etag_generator_tag, Etag::strong_generator())
}

///|
/// Layer providing a weak metadata-based EtagGenerator (Effect Etag.layerWeak).
pub fn[E] Etag::layer_weak() -> @Layer.Layer[E] {
  @Layer.Layer::succeed(etag_generator_tag, Etag::weak_generator())
}
