/// - **Overlay**: builder-values — Standard MIME type and file extension lookup tables (Effect Mime).

///|
/// Standard MIME type lookup namespace (Effect Mime).
pub(all) struct Mime {}

///|
let mime_entries : Array[(String, Array[String])] = [
  ("text/html", ["html", "htm", "shtml"]),
  ("text/css", ["css"]),
  ("text/javascript", ["js", "mjs"]),
  ("text/plain", ["txt", "text", "conf", "def", "list", "log", "in", "ini"]),
  ("text/csv", ["csv"]),
  ("text/markdown", ["md", "markdown"]),
  ("text/xml", ["xml"]),
  ("text/yaml", ["yaml", "yml"]),
  ("text/calendar", ["ics", "ifb"]),
  ("text/event-stream", ["sse"]),
  ("text/vtt", ["vtt"]),
  ("application/json", ["json", "map"]),
  ("application/ld+json", ["jsonld"]),
  ("application/manifest+json", ["webmanifest"]),
  ("application/problem+json", ["problem+json"]),
  ("application/xml", ["xsl", "xsd", "rng"]),
  ("application/xhtml+xml", ["xhtml", "xht"]),
  ("application/rss+xml", ["rss"]),
  ("application/atom+xml", ["atom"]),
  ("application/pdf", ["pdf"]),
  ("application/wasm", ["wasm"]),
  ("application/zip", ["zip"]),
  ("application/gzip", ["gz"]),
  ("application/x-tar", ["tar"]),
  ("application/x-7z-compressed", ["7z"]),
  ("application/x-rar-compressed", ["rar"]),
  ("application/x-bzip2", ["bz2"]),
  ("application/zstd", ["zst"]),
  (
    "application/octet-stream",
    [
      "bin", "dms", "lrf", "mar", "so", "dist", "pkg", "dump", "elc", "deploy", "exe",
      "dll", "deb", "dmg", "iso", "img", "msi", "msp", "msm",
    ],
  ),
  ("application/graphql", ["graphql", "gql"]),
  ("application/x-www-form-urlencoded", ["urlencoded"]),
  ("application/rtf", ["rtf"]),
  ("application/msword", ["doc", "dot"]),
  (
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    ["docx"],
  ),
  ("application/vnd.ms-excel", ["xls", "xlm", "xla", "xlc", "xlt", "xlw"]),
  (
    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    ["xlsx"],
  ),
  ("application/vnd.ms-powerpoint", ["ppt", "pps", "pot"]),
  (
    "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    ["pptx"],
  ),
  ("application/vnd.ms-fontobject", ["eot"]),
  ("application/sql", ["sql"]),
  ("application/toml", ["toml"]),
  ("application/protobuf", ["proto"]),
  ("image/png", ["png"]),
  ("image/jpeg", ["jpg", "jpeg", "jpe"]),
  ("image/gif", ["gif"]),
  ("image/webp", ["webp"]),
  ("image/avif", ["avif"]),
  ("image/svg+xml", ["svg", "svgz"]),
  ("image/x-icon", ["ico"]),
  ("image/bmp", ["bmp"]),
  ("image/tiff", ["tif", "tiff"]),
  ("image/heic", ["heic"]),
  ("image/heif", ["heif"]),
  ("font/woff", ["woff"]),
  ("font/woff2", ["woff2"]),
  ("font/ttf", ["ttf"]),
  ("font/otf", ["otf"]),
  ("audio/mpeg", ["mp3", "mpga", "mp2", "mp2a", "m2a", "m3a"]),
  ("audio/wav", ["wav"]),
  ("audio/ogg", ["oga", "ogg", "spx", "opus"]),
  ("audio/flac", ["flac"]),
  ("audio/aac", ["aac"]),
  ("audio/webm", ["weba"]),
  ("audio/mp4", ["m4a", "mp4a"]),
  ("audio/midi", ["mid", "midi"]),
  ("video/mp4", ["mp4", "mp4v", "mpg4"]),
  ("video/webm", ["webm"]),
  ("video/ogg", ["ogv"]),
  ("video/mpeg", ["mpeg", "mpg", "mpe", "m1v", "m2v"]),
  ("video/quicktime", ["qt", "mov"]),
  ("video/x-msvideo", ["avi"]),
  ("video/x-matroska", ["mkv"]),
]

///|
fn normalize_media_type(media_type : String) -> String {
  let base = match media_type.split_once(";") {
    Some((head, _)) => head.to_owned()
    None => media_type
  }
  trim_str(base).to_lower()
}

///|
fn extract_mime_extension(path : String) -> String? {
  let chars = path.to_array()
  let mut last_sep = -1
  for i = 0; i < chars.length(); i = i + 1 {
    if chars[i] == '/' || chars[i] == '\\' {
      last_sep = i
    }
  }
  let has_path = last_sep >= 0
  let basename = if has_path {
    slice_chars(chars, last_sep + 1, chars.length())
  } else {
    path
  }
  if basename == "" {
    return None
  }
  let base_chars = basename.to_array()
  let mut last_dot = -1
  for i = 0; i < base_chars.length(); i = i + 1 {
    if base_chars[i] == '.' {
      last_dot = i
    }
  }
  if last_dot < 0 {
    if has_path {
      return None
    }
    return Some(basename.to_lower())
  }
  if last_dot == 0 || last_dot == base_chars.length() - 1 {
    return None
  }
  Some(slice_chars(base_chars, last_dot + 1, base_chars.length()).to_lower())
}

///|
/// Return the standard MIME type for a file path, file name, or extension
/// (Effect Mime.getType).
pub fn Mime::get_type(path : String) -> String? {
  guard extract_mime_extension(path) is Some(ext) else { return None }
  for entry in mime_entries {
    for candidate in entry.1 {
      if candidate == ext {
        return Some(entry.0)
      }
    }
  }
  None
}

///|
/// Return the default file extension for a standard MIME type
/// (Effect Mime.getExtension).
pub fn Mime::get_extension(media_type : String) -> String? {
  let norm = normalize_media_type(media_type)
  for entry in mime_entries {
    if entry.0 == norm && !entry.1.is_empty() {
      return Some(entry.1[0])
    }
  }
  None
}

///|
/// Return every file extension associated with a standard MIME type
/// (Effect Mime.getAllExtensions).
pub fn Mime::get_all_extensions(media_type : String) -> Array[String]? {
  let norm = normalize_media_type(media_type)
  for entry in mime_entries {
    if entry.0 == norm {
      return Some(entry.1.copy())
    }
  }
  None
}
