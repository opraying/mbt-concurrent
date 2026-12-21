/// - **Overlay**: builder-values — Effect-v4 `Path` service: POSIX path algebra ported from Node's `path.posix` (identical on every target).

///|
/// Path manipulation service (Effect `Path`). The implementation is the POSIX algebra
/// Effect ships as its default layer: `/` is the only separator on every target and no
/// drive letters are interpreted. `resolve` and `relative` consult the current working
/// directory through the function given to `Path::posix`.
pub struct Path {
  priv cwd : () -> String
}

///|
/// The parts of a path as produced by `Path::parse` and consumed by `Path::format`
/// (Effect `Path.Parsed`): `/home/u/file.txt` has root `/`, dir `/home/u`, base
/// `file.txt`, ext `.txt` and name `file`.
#derive(Eq, @debug.Debug)
pub(all) struct ParsedPath {
  root : String
  dir : String
  base : String
  ext : String
  name : String
}

///|
/// Construct the POSIX `Path` service. `cwd` supplies the working directory used to
/// resolve relative paths; it defaults to the process working directory (`/` when the
/// host does not expose one).
pub fn Path::posix(cwd? : () -> String) -> Path {
  match cwd {
    Some(f) => { cwd: f, }
    None => { cwd: () => @env.current_dir().unwrap_or("/"), }
  }
}

///|
fn path_chars(s : StringView) -> Array[Char] {
  let out : Array[Char] = []
  for c in s {
    out.push(c)
  }
  out
}

///|
fn path_str(chars : ArrayView[Char]) -> String {
  let sb = StringBuilder()
  for c in chars {
    sb.write_char(c)
  }
  sb.to_string()
}

///|
fn path_last_slash(chars : Array[Char]) -> Int32 {
  let mut i = chars.length() - 1
  while i >= 0 {
    if chars[i] == '/' {
      return i
    }
    i -= 1
  }
  -1
}

///|
/// Resolve `.` and `..` segments (Node `normalizeString` with a `/` separator).
fn path_normalize_string(path : Array[Char], allow_above_root : Bool) -> String {
  let res : Array[Char] = []
  let mut last_segment_length = 0
  let mut last_slash = -1
  let mut dots = 0
  let mut code = '\u{0}'
  let n = path.length()
  let mut i = 0
  while i <= n {
    if i < n {
      code = path[i]
    } else if code == '/' {
      break
    } else {
      code = '/'
    }
    if code == '/' {
      if last_slash == i - 1 || dots == 1 {
        // empty segment or "."
      } else if dots == 2 {
        let mut handled = false
        if res.length() < 2 ||
          last_segment_length != 2 ||
          res[res.length() - 1] != '.' ||
          res[res.length() - 2] != '.' {
          if res.length() > 2 {
            let idx = path_last_slash(res)
            if idx != res.length() - 1 {
              if idx == -1 {
                res.clear()
                last_segment_length = 0
              } else {
                res.truncate(idx)
                last_segment_length = res.length() - 1 - path_last_slash(res)
              }
              handled = true
            }
          } else if res.length() == 2 || res.length() == 1 {
            res.clear()
            last_segment_length = 0
            handled = true
          }
        }
        if !handled && allow_above_root {
          if res.length() > 0 {
            res.push('/')
          }
          res.push('.')
          res.push('.')
          last_segment_length = 2
        }
      } else {
        if res.length() > 0 {
          res.push('/')
        }
        for k in (last_slash + 1)..<i {
          res.push(path[k])
        }
        last_segment_length = i - last_slash - 1
      }
      last_slash = i
      dots = 0
    } else if code == '.' && dots != -1 {
      dots += 1
    } else {
      dots = -1
    }
    i += 1
  }
  path_str(res[:])
}

///|
/// The path segment separator, always `/`.
pub fn Path::sep(_self : Path) -> String {
  "/"
}

///|
/// Whether `path` starts at the root.
pub fn Path::is_absolute(_self : Path, path : StringView) -> Bool {
  path.length() > 0 && path_chars(path)[0] == '/'
}

///|
/// Collapse `.`, `..` and repeated separators, keeping a trailing separator; the empty
/// path normalises to `.`.
pub fn Path::normalize(self : Path, path : StringView) -> String {
  let chars = path_chars(path)
  if chars.is_empty() {
    return "."
  }
  let absolute = self.is_absolute(path)
  let trailing = chars[chars.length() - 1] == '/'
  let mut out = path_normalize_string(chars, !absolute)
  if out.is_empty() && !absolute {
    out = "."
  }
  if !out.is_empty() && trailing {
    out = out + "/"
  }
  if absolute {
    "/" + out
  } else {
    out
  }
}

///|
/// Join the non-empty `segments` with `/` and normalise the result; no segments (or only
/// empty ones) give `.`.
pub fn Path::join(self : Path, segments : ArrayView[String]) -> String {
  let sb = StringBuilder()
  let mut any = false
  for seg in segments {
    if !seg.is_empty() {
      if any {
        sb.write_char('/')
      }
      sb.write_string(seg)
      any = true
    }
  }
  if !any {
    return "."
  }
  self.normalize(sb.to_string())
}

///|
/// Resolve `segments` right to left into an absolute path, stopping at the first absolute
/// segment and falling back to the working directory; the result is normalised and has
/// no trailing separator.
pub fn Path::resolve(self : Path, segments : ArrayView[String]) -> String {
  let mut resolved = ""
  let mut absolute = false
  let mut i = segments.length() - 1
  while i >= -1 && !absolute {
    let path = if i >= 0 { segments[i] } else { (self.cwd)() }
    i -= 1
    if path.is_empty() {
      continue
    }
    resolved = path + "/" + resolved
    absolute = self.is_absolute(path)
  }
  let out = path_normalize_string(path_chars(resolved), !absolute)
  if absolute {
    "/" + out
  } else if out.is_empty() {
    "."
  } else {
    out
  }
}

///|
/// The relative path that leads from `from` to `to` (both resolved first); equal paths
/// give the empty string.
pub fn Path::relative(self : Path, from : String, to : String) -> String {
  if from == to {
    return ""
  }
  let from_s = self.resolve([from][:])
  let to_s = self.resolve([to][:])
  if from_s == to_s {
    return ""
  }
  let f = path_chars(from_s)
  let t = path_chars(to_s)
  let mut from_start = 1
  while from_start < f.length() && f[from_start] == '/' {
    from_start += 1
  }
  let from_end = f.length()
  let from_len = from_end - from_start
  let mut to_start = 1
  while to_start < t.length() && t[to_start] == '/' {
    to_start += 1
  }
  let to_len = t.length() - to_start
  let length = if from_len < to_len { from_len } else { to_len }
  let mut last_common_sep = -1
  let mut i = 0
  while i <= length {
    if i == length {
      if to_len > length {
        if t[to_start + i] == '/' {
          return path_str(t[to_start + i + 1:])
        } else if i == 0 {
          return path_str(t[to_start + i:])
        }
      } else if from_len > length {
        if f[from_start + i] == '/' {
          last_common_sep = i
        } else if i == 0 {
          last_common_sep = 0
        }
      }
      break
    }
    let fc = f[from_start + i]
    if fc != t[to_start + i] {
      break
    } else if fc == '/' {
      last_common_sep = i
    }
    i += 1
  }
  let out = StringBuilder()
  let mut any = false
  let mut k = from_start + last_common_sep + 1
  while k <= from_end {
    if k == from_end || f[k] == '/' {
      out.write_string(if any { "/.." } else { ".." })
      any = true
    }
    k += 1
  }
  if any {
    out.write_string(path_str(t[to_start + last_common_sep:]))
    out.to_string()
  } else {
    to_start += last_common_sep
    if to_start < t.length() && t[to_start] == '/' {
      to_start += 1
    }
    path_str(t[to_start:])
  }
}

///|
/// The directory part of `path` (everything before the last segment), `.` when there is none.
pub fn Path::dirname(_self : Path, path : StringView) -> String {
  let chars = path_chars(path)
  if chars.is_empty() {
    return "."
  }
  let has_root = chars[0] == '/'
  let mut end = -1
  let mut matched_slash = true
  let mut i = chars.length() - 1
  while i >= 1 {
    if chars[i] == '/' {
      if !matched_slash {
        end = i
        break
      }
    } else {
      matched_slash = false
    }
    i -= 1
  }
  if end == -1 {
    return if has_root { "/" } else { "." }
  }
  if has_root && end == 1 {
    return "//"
  }
  path_str(chars[0:end])
}

///|
/// The last segment of `path`, ignoring trailing separators; a matching `suffix` is
/// removed from the end unless it is the whole segment.
pub fn Path::basename(
  _self : Path,
  path : StringView,
  suffix~ : String = "",
) -> String {
  let chars = path_chars(path)
  let ext = path_chars(suffix)
  let mut start = 0
  let mut end = -1
  let mut matched_slash = true
  if ext.length() > 0 && ext.length() <= chars.length() {
    if ext.length() == chars.length() && suffix == path.to_owned() {
      return ""
    }
    let mut ext_idx = ext.length() - 1
    let mut first_non_slash_end = -1
    let mut i = chars.length() - 1
    while i >= 0 {
      let code = chars[i]
      if code == '/' {
        if !matched_slash {
          start = i + 1
          break
        }
      } else {
        if first_non_slash_end == -1 {
          matched_slash = false
          first_non_slash_end = i + 1
        }
        if ext_idx >= 0 {
          if code == ext[ext_idx] {
            ext_idx -= 1
            if ext_idx == -1 {
              end = i
            }
          } else {
            ext_idx = -1
            end = first_non_slash_end
          }
        }
      }
      i -= 1
    }
    if start == end {
      end = first_non_slash_end
    } else if end == -1 {
      end = chars.length()
    }
    if end < start {
      return ""
    }
    return path_str(chars[start:end])
  }
  let mut i = chars.length() - 1
  while i >= 0 {
    if chars[i] == '/' {
      if !matched_slash {
        start = i + 1
        break
      }
    } else if end == -1 {
      matched_slash = false
      end = i + 1
    }
    i -= 1
  }
  if end == -1 {
    return ""
  }
  path_str(chars[start:end])
}

///|
/// Scan the last segment for its extension: returns `(start_dot, start_part, end)` with
/// `start_dot == -1` when the segment has no extension.
fn path_scan_ext(chars : Array[Char], start : Int32) -> (Int32, Int32, Int32) {
  let mut start_dot = -1
  let mut start_part = 0
  let mut end = -1
  let mut matched_slash = true
  let mut pre_dot_state = 0
  let mut i = chars.length() - 1
  while i >= start {
    let code = chars[i]
    if code == '/' {
      if !matched_slash {
        start_part = i + 1
        break
      }
      i -= 1
      continue
    }
    if end == -1 {
      matched_slash = false
      end = i + 1
    }
    if code == '.' {
      if start_dot == -1 {
        start_dot = i
      } else if pre_dot_state != 1 {
        pre_dot_state = 1
      }
    } else if start_dot != -1 {
      pre_dot_state = -1
    }
    i -= 1
  }
  if start_dot == -1 ||
    end == -1 ||
    pre_dot_state == 0 ||
    (pre_dot_state == 1 && start_dot == end - 1 && start_dot == start_part + 1) {
    (-1, start_part, end)
  } else {
    (start_dot, start_part, end)
  }
}

///|
/// The extension of the last segment including its leading dot, or the empty string
/// (`.bashrc` and `..` have none).
pub fn Path::extname(_self : Path, path : StringView) -> String {
  let chars = path_chars(path)
  let (start_dot, _, end) = path_scan_ext(chars, 0)
  if start_dot == -1 {
    ""
  } else {
    path_str(chars[start_dot:end])
  }
}

///|
/// Split `path` into root, dir, base, ext and name.
pub fn Path::parse(_self : Path, path : StringView) -> ParsedPath {
  let chars = path_chars(path)
  if chars.is_empty() {
    return { root: "", dir: "", base: "", ext: "", name: "", }
  }
  let absolute = chars[0] == '/'
  let (start_dot, start_part, end) = path_scan_ext(
    chars,
    if absolute {
      1
    } else {
      0
    },
  )
  let from = if start_part == 0 && absolute { 1 } else { start_part }
  let mut base = ""
  let mut name = ""
  let mut ext = ""
  if start_dot == -1 {
    if end != -1 {
      base = path_str(chars[from:end])
      name = base
    }
  } else {
    name = path_str(chars[from:start_dot])
    base = path_str(chars[from:end])
    ext = path_str(chars[start_dot:end])
  }
  let dir = if start_part > 0 {
    path_str(chars[0:start_part - 1])
  } else if absolute {
    "/"
  } else {
    ""
  }
  { root: if absolute { "/" } else { "" }, dir, base, ext, name, }
}

///|
/// Rebuild a path from its parts: `dir` (or `root`) and `base` (or `name` plus
/// `ext`, given a leading `.` when it has none) joined by `/`, unless `dir` is the
/// root (Effect / Node `path.format`).
pub fn Path::format(_self : Path, parsed : ParsedPath) -> String {
  let dir = if parsed.dir.is_empty() { parsed.root } else { parsed.dir }
  let base = if parsed.base.is_empty() {
    let ext = if parsed.ext.is_empty() || parsed.ext.has_prefix(".") {
      parsed.ext
    } else {
      "." + parsed.ext
    }
    parsed.name + ext
  } else {
    parsed.base
  }
  if dir.is_empty() {
    base
  } else if dir == parsed.root {
    dir + base
  } else {
    dir + "/" + base
  }
}

///|
/// Resolve `input` against `root` only if the result stays inside `root`: returns `None`
/// for absolute inputs and for inputs that escape through `..`.
pub fn Path::resolve_within(
  self : Path,
  root : String,
  input : String,
) -> String? {
  if !self.parse(input).root.is_empty() {
    return None
  }
  let base = self.resolve([root][:])
  let candidate = self.resolve([base, input][:])
  let relative = self.relative(base, candidate)
  if relative == ".." ||
    relative.has_prefix("../") ||
    self.is_absolute(relative) {
    None
  } else {
    Some(candidate)
  }
}

///|
/// Namespace-prefixed form of `path`; a Windows-only notion, so POSIX returns `path` unchanged.
pub fn Path::to_namespaced_path(_self : Path, path : String) -> String {
  path
}

///|
fn path_hex_value(c : Char) -> Int32? {
  if c >= '0' && c <= '9' {
    Some(c.to_int() - '0'.to_int())
  } else if c >= 'a' && c <= 'f' {
    Some(c.to_int() - 'a'.to_int() + 10)
  } else if c >= 'A' && c <= 'F' {
    Some(c.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
/// Convert an absolute-or-relative `path` to a `file://` URL string: the path is
/// resolved, a trailing separator is kept, and every byte outside the URL path-safe
/// set is percent-encoded as UTF-8.
pub fn Path::to_file_url(self : Path, path : String) -> String {
  let mut resolved = self.resolve([path][:])
  if path.has_suffix("/") && !resolved.has_suffix("/") {
    resolved = resolved + "/"
  }
  let sb = StringBuilder()
  sb.write_string("file://")
  let hex = "0123456789ABCDEF"
  for b in @utf8.encode(resolved) {
    let c = b.to_int().unsafe_to_char()
    let safe = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      "-._~/!$&'()*+,;=:@[]|".contains_char(c)
    if safe {
      sb.write_char(c)
    } else {
      sb.write_char('%')
      sb.write_char(hex.get_char(b.to_int() / 16).unwrap())
      sb.write_char(hex.get_char(b.to_int() % 16).unwrap())
    }
  }
  sb.to_string()
}

///|
/// Removes "." and ".." path segments (also percent-encoded as "%2e") the way
/// a WHATWG URL parser does, so a dot segment at the end leaves a trailing "/".
fn path_url_remove_dot_segments(path : String) -> String {
  let segments = path.split("/").map(s => s.to_owned()).to_array()
  // `path` starts with "/", so the first segment is empty.
  let out : Array[String] = []
  let n = segments.length()
  for i = 1; i < n; i = i + 1 {
    let seg = segments[i].to_lower()
    let last = i == n - 1
    if seg == "." || seg == "%2e" {
      if last {
        out.push("")
      }
    } else if seg == ".." || seg == ".%2e" || seg == "%2e." || seg == "%2e%2e" {
      ignore(out.pop())
      if last {
        out.push("")
      }
    } else {
      out.push(segments[i])
    }
  }
  "/" + out.join("/")
}

///|
/// Convert a `file://` URL string to a path (Effect `Path.fromFileUrl`, after
/// WHATWG URL parsing: backslashes read as "/", "localhost" as no host, dot
/// segments removed, query and fragment dropped). Raises `BadArgument` with Effect's
/// descriptions when the scheme is not `file`, the host is not empty, or the path
/// holds an encoded "/", and with no description when the percent-decoding fails
/// (a malformed escape or bytes that are not UTF-8).
pub fn Path::from_file_url(
  _self : Path,
  url : StringView,
) -> String raise PlatformError {
  let bad = (description : String) => {
    PlatformError::bad_argument(
      module_name="Path",
      method_name="fromFileUrl",
      description~,
    )
  }
  let text = url.to_owned()
  guard text.length() >= 5 && text[:5].to_owned().to_lower() == "file:" else {
    raise bad("URL must be of scheme file")
  }
  let mut rest = path_chars(text[5:]).map(c => if c == '\\' { '/' } else { c })
  if rest.length() >= 2 && rest[0] == '/' && rest[1] == '/' {
    let mut host_end = 2
    while host_end < rest.length() && rest[host_end] != '/' {
      host_end += 1
    }
    let host = path_str(rest[2:host_end]).to_lower()
    guard host.is_empty() || host == "localhost" else {
      raise bad("Invalid file URL host")
    }
    rest = rest[host_end:].to_owned()
  }
  let mut end = 0
  while end < rest.length() && rest[end] != '?' && rest[end] != '#' {
    end += 1
  }
  let raw = path_str(rest[0:end])
  let pathname = path_url_remove_dot_segments(
    if raw.has_prefix("/") {
      raw
    } else {
      "/" + raw
    },
  )
  let chars = path_chars(pathname)
  for i = 0; i + 2 < chars.length(); i = i + 1 {
    if chars[i] == '%' &&
      chars[i + 1] == '2' &&
      (chars[i + 2] == 'f' || chars[i + 2] == 'F') {
      raise bad("must not include encoded / characters")
    }
  }
  let decode_failed = PlatformError::bad_argument(
    module_name="Path",
    method_name="fromFileUrl",
  )
  let bytes : Array[Byte] = []
  let plain = StringBuilder()
  let flush = () => {
    for b in @utf8.encode(plain.to_string()) {
      bytes.push(b)
    }
    plain.reset()
  }
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if c == '%' {
      guard i + 2 < chars.length() &&
        path_hex_value(chars[i + 1]) is Some(hi) &&
        path_hex_value(chars[i + 2]) is Some(lo) else {
        raise decode_failed
      }
      flush()
      bytes.push((hi * 16 + lo).to_byte())
      i += 3
    } else {
      plain.write_char(c)
      i += 1
    }
  }
  flush()
  @utf8.decode(Bytes::from_array(bytes)) catch {
    _ => raise decode_failed
  }
}

///|
let path_service_tag : @Layer.ServiceTag[Path] = @Layer.ServiceTag::new(
  "Platform.Path",
)

///|
/// The `@Layer.ServiceTag` under which a `Path` service is registered in a `@Layer.Context`.
pub fn Path::tag() -> @Layer.ServiceTag[Path] {
  path_service_tag
}

///|
/// A layer providing this `Path` service under `Path::tag()`.
pub fn[E] Path::layer(self : Path) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(path_service_tag, self)
}

///|
/// A layer providing the POSIX `Path` implementation under `Path::tag()` (Effect `Path.layer`).
pub fn[E] Path::layer_posix() -> @Layer.Layer[E] {
  Path::posix().layer()
}
