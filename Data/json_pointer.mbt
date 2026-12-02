/// - **Overlay**: builder-values — RFC 6901 `JsonPointer` value type: token escaping, parsing/formatting, URI fragments, and resolution against core `Json`.

///|
/// Error raised when a string is not a valid RFC 6901 JSON Pointer.
///
/// - `MissingLeadingSlash(pointer)`: a non-empty pointer does not start with `/`.
/// - `InvalidEscape(pointer)`: a `~` is not followed by `0` or `1`.
#derive(Eq, @debug.Debug)
pub(all) suberror JsonPointerError {
  MissingLeadingSlash(String)
  InvalidEscape(String)
}

///|
pub impl Show for JsonPointerError with fn output(self, logger) {
  match self {
    MissingLeadingSlash(pointer) =>
      logger.write_string(
        "Invalid JSON Pointer, it must start with \"/\": \{pointer.escape()}",
      )
    InvalidEscape(pointer) =>
      logger.write_string("Invalid JSON Pointer escape: \{pointer.escape()}")
  }
}

///|
pub extend JsonPointerError with Show::{output, to_string}

///|
/// An RFC 6901 JSON Pointer: an ordered list of unescaped reference tokens.
/// The empty pointer (no tokens) refers to the whole document.
#derive(Eq, Hash, @debug.Debug)
pub struct JsonPointer {
  priv tokens : Array[String]
}

///|
pub impl Show for JsonPointer with fn output(self, logger) {
  logger.write_string(self.format())
}

///|
pub extend JsonPointer with Show::{output, to_string}

///|
pub impl ToJson for JsonPointer with fn to_json(self) {
  Json::string(self.format())
}

///|
pub extend JsonPointer with ToJson::{to_json}

///|
/// Escape one reference token per RFC 6901: `~` becomes `~0` and `/` becomes `~1`.
pub fn JsonPointer::escape_token(token : StringView) -> String {
  let sb = StringBuilder()
  for c in token {
    if c == '~' {
      sb.write_string("~0")
    } else if c == '/' {
      sb.write_string("~1")
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// Decode one escaped reference token per RFC 6901: `~1` becomes `/` and `~0`
/// becomes `~` (so `~01` decodes to `~1`). A `~` followed by anything else is kept.
pub fn JsonPointer::unescape_token(token : StringView) -> String {
  let chars = token.to_owned().to_array()
  let sb = StringBuilder()
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if c == '~' && i + 1 < chars.length() && chars[i + 1] == '1' {
      sb.write_char('/')
      i += 2
    } else if c == '~' && i + 1 < chars.length() && chars[i + 1] == '0' {
      sb.write_char('~')
      i += 2
    } else {
      sb.write_char(c)
      i += 1
    }
  }
  sb.to_string()
}

///|
/// The empty pointer `""`, which refers to the whole document.
pub fn JsonPointer::root() -> JsonPointer {
  { tokens: [], }
}

///|
/// Build a pointer from already-unescaped reference tokens.
#alias(make)
pub fn JsonPointer::from_tokens(tokens : ArrayView[String]) -> JsonPointer {
  { tokens: tokens.to_owned(), }
}

///|
fn json_pointer_split(pointer : String) -> Array[String] {
  // caller guarantees: pointer starts with '/'
  let out : Array[String] = []
  let sb = StringBuilder()
  let mut first = true
  for c in pointer {
    if first {
      first = false
      continue
    }
    if c == '/' {
      out.push(JsonPointer::unescape_token(sb.to_string()))
      sb.reset()
    } else {
      sb.write_char(c)
    }
  }
  out.push(JsonPointer::unescape_token(sb.to_string()))
  out
}

///|
fn json_pointer_has_bad_escape(pointer : String) -> Bool {
  let chars = pointer.to_array()
  for i in 0..<chars.length() {
    if chars[i] == '~' &&
      (i + 1 >= chars.length() || (chars[i + 1] != '0' && chars[i + 1] != '1')) {
      return true
    }
  }
  false
}

///|
/// Parse the string form of a JSON Pointer (`""` is the root, otherwise it must
/// start with `/` and every `~` must be followed by `0` or `1`).
pub fn JsonPointer::parse(
  pointer : StringView,
) -> JsonPointer raise JsonPointerError {
  let pointer = pointer.to_owned()
  if pointer == "" {
    return JsonPointer::root()
  }
  if !pointer.has_prefix("/") {
    raise MissingLeadingSlash(pointer)
  }
  if json_pointer_has_bad_escape(pointer) {
    raise InvalidEscape(pointer)
  }
  { tokens: json_pointer_split(pointer), }
}

///|
/// Render the pointer in its RFC 6901 string form (`""` for the root).
pub fn JsonPointer::format(self : JsonPointer) -> String {
  let sb = StringBuilder()
  for token in self.tokens {
    sb.write_char('/')
    sb.write_string(JsonPointer::escape_token(token))
  }
  sb.to_string()
}

///|
/// Return a copy of the unescaped reference tokens.
pub fn JsonPointer::tokens(self : JsonPointer) -> Array[String] {
  self.tokens.copy()
}

///|
/// Number of reference tokens (`0` for the root pointer).
pub fn JsonPointer::length(self : JsonPointer) -> Int32 {
  self.tokens.length()
}

///|
/// Return `true` when the pointer refers to the whole document.
pub fn JsonPointer::is_root(self : JsonPointer) -> Bool {
  self.tokens.is_empty()
}

///|
/// Return a new pointer with one more (unescaped) reference token.
pub fn JsonPointer::append(
  self : JsonPointer,
  token : StringView,
) -> JsonPointer {
  let tokens = self.tokens.copy()
  tokens.push(token.to_owned())
  { tokens, }
}

///|
/// Return a new pointer addressing array element `index` below this pointer.
pub fn JsonPointer::append_index(
  self : JsonPointer,
  index : Int32,
) -> JsonPointer {
  self.append(index.to_string())
}

///|
/// Return a new pointer made of this pointer's tokens followed by `other`'s.
pub fn JsonPointer::concat(
  self : JsonPointer,
  other : JsonPointer,
) -> JsonPointer {
  let tokens = self.tokens.copy()
  for token in other.tokens {
    tokens.push(token)
  }
  { tokens, }
}

///|
/// The pointer to the parent location, or `None` for the root pointer.
pub fn JsonPointer::parent(self : JsonPointer) -> JsonPointer? {
  let n = self.tokens.length()
  if n == 0 {
    None
  } else {
    Some({ tokens: self.tokens[0:n - 1].to_owned(), })
  }
}

///|
/// The last reference token, or `None` for the root pointer.
pub fn JsonPointer::last(self : JsonPointer) -> String? {
  self.tokens.last()
}

///|
/// Return `true` when every token of `self` is a leading token of `other`
/// (a pointer is a prefix of itself).
pub fn JsonPointer::is_prefix_of(
  self : JsonPointer,
  other : JsonPointer,
) -> Bool {
  if self.tokens.length() > other.tokens.length() {
    return false
  }
  for i in 0..<self.tokens.length() {
    if self.tokens[i] != other.tokens[i] {
      return false
    }
  }
  true
}

///|
// Converts a reference token to a non-negative array index: `0` or digits
// without a leading zero. Indexes too large for Int32 saturate.
fn json_pointer_array_index(token : String) -> Int32? {
  if token == "" {
    return None
  }
  let mut value = 0L
  let mut count = 0
  for c in token {
    if c < '0' || c > '9' {
      return None
    }
    if count == 1 && value == 0L {
      return None
    }
    if value < 4294967296L {
      value = value * 10L + (c.to_int() - 48).to_int64()
    }
    count += 1
  }
  if value > 2147483647L {
    Some(2147483647)
  } else {
    Some(value.to_int())
  }
}

///|
/// Resolve the pointer against `document`. Returns `None` when a token names a
/// missing object member, is not a valid in-bounds array index (`-` never
/// resolves, leading zeros are rejected), or steps into a scalar.
#alias(resolve)
pub fn JsonPointer::get(self : JsonPointer, document : Json) -> Json? {
  let mut cur = document
  for token in self.tokens {
    match cur {
      Array(items) =>
        match json_pointer_array_index(token) {
          Some(index) if index < items.length() => cur = items[index]
          _ => return None
        }
      Object(members) =>
        match members.get(token) {
          Some(value) => cur = value
          None => return None
        }
      _ => return None
    }
  }
  Some(cur)
}

///|
/// Return `true` when the pointer resolves to a value inside `document`.
pub fn JsonPointer::has(self : JsonPointer, document : Json) -> Bool {
  self.get(document) is Some(_)
}

///|
fn json_pointer_hex_digit(n : Int32) -> Char {
  if n < 10 {
    Int32::unsafe_to_char(48 + n)
  } else {
    Int32::unsafe_to_char(55 + n)
  }
}

///|
fn json_pointer_write_percent(sb : StringBuilder, byte : Int32) -> Unit {
  sb.write_char('%')
  sb.write_char(json_pointer_hex_digit(byte / 16))
  sb.write_char(json_pointer_hex_digit(byte % 16))
}

///|
// Characters JavaScript's `encodeURI` leaves alone, minus `#` (always encoded here).
fn json_pointer_uri_unreserved(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  ";,/?:@&=+$-_.!~*'()".contains_char(c)
}

///|
/// Format a single JSON Pointer reference token for use inside a URI fragment:
/// applies `escape_token`, then UTF-8 percent-encoding like JavaScript's `encodeURI`
/// with `#` encoded as `%23`. Unpaired surrogates are encoded as U+FFFD.
pub fn JsonPointer::format_uri_fragment_token(token : StringView) -> String {
  let sb = StringBuilder()
  for c in JsonPointer::escape_token(token) {
    if json_pointer_uri_unreserved(c) {
      sb.write_char(c)
      continue
    }
    let raw = c.to_int()
    let code = if raw >= 0xD800 && raw <= 0xDFFF { 0xFFFD } else { raw }
    if code < 0x80 {
      json_pointer_write_percent(sb, code)
    } else if code < 0x800 {
      json_pointer_write_percent(sb, 0xC0 + (code >> 6))
      json_pointer_write_percent(sb, 0x80 + (code & 0x3F))
    } else if code < 0x10000 {
      json_pointer_write_percent(sb, 0xE0 + (code >> 12))
      json_pointer_write_percent(sb, 0x80 + ((code >> 6) & 0x3F))
      json_pointer_write_percent(sb, 0x80 + (code & 0x3F))
    } else {
      json_pointer_write_percent(sb, 0xF0 + (code >> 18))
      json_pointer_write_percent(sb, 0x80 + ((code >> 12) & 0x3F))
      json_pointer_write_percent(sb, 0x80 + ((code >> 6) & 0x3F))
      json_pointer_write_percent(sb, 0x80 + (code & 0x3F))
    }
  }
  sb.to_string()
}

///|
/// Format the pointer as a URI fragment (`#` for the root): each token is
/// escaped with `escape_token`, then percent-encoded as UTF-8 like JavaScript's
/// `encodeURI`, with `#` encoded as `%23`. Unpaired surrogates are encoded as U+FFFD.
pub fn JsonPointer::format_uri_fragment(self : JsonPointer) -> String {
  let sb = StringBuilder()
  sb.write_char('#')
  for token in self.tokens {
    sb.write_char('/')
    sb.write_string(JsonPointer::format_uri_fragment_token(token))
  }
  sb.to_string()
}

///|
fn json_pointer_hex_value(c : Char) -> Int32 {
  if c >= '0' && c <= '9' {
    c.to_int() - 48
  } else if c >= 'a' && c <= 'f' {
    c.to_int() - 87
  } else if c >= 'A' && c <= 'F' {
    c.to_int() - 55
  } else {
    -1
  }
}

///|
// Reads `%XX` at `i`; -1 when malformed.
fn json_pointer_read_percent(chars : Array[Char], i : Int32) -> Int32 {
  if i + 2 >= chars.length() || chars[i] != '%' {
    return -1
  }
  let hi = json_pointer_hex_value(chars[i + 1])
  let lo = json_pointer_hex_value(chars[i + 2])
  if hi < 0 || lo < 0 {
    -1
  } else {
    hi * 16 + lo
  }
}

///|
// Strict percent-decoding (as JavaScript's `decodeURIComponent`) of text that
// may only contain `encodeURI`-unreserved characters and `%XX` escapes.
fn json_pointer_percent_decode(encoded : String) -> String? {
  let chars = encoded.to_array()
  let sb = StringBuilder()
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if c != '%' {
      if !json_pointer_uri_unreserved(c) {
        return None
      }
      sb.write_char(c)
      i += 1
      continue
    }
    let b0 = json_pointer_read_percent(chars, i)
    if b0 < 0 {
      return None
    }
    i += 3
    if b0 < 0x80 {
      sb.write_char(Int32::unsafe_to_char(b0))
      continue
    }
    let (extra, min) = if b0 >= 0xC2 && b0 <= 0xDF {
      (1, 0x80)
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      (2, 0x800)
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      (3, 0x10000)
    } else {
      return None
    }
    let mut code = if extra == 1 {
      b0 & 0x1F
    } else if extra == 2 {
      b0 & 0x0F
    } else {
      b0 & 0x07
    }
    for _ in 0..<extra {
      let b = json_pointer_read_percent(chars, i)
      if b < 0x80 || b > 0xBF {
        return None
      }
      code = (code << 6) + (b & 0x3F)
      i += 3
    }
    if code < min || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF) {
      return None
    }
    sb.write_char(Int32::unsafe_to_char(code))
  }
  Some(sb.to_string())
}

///|
/// Decode a JSON Pointer URI fragment (e.g. `#/users/a~1b`) into its raw RFC 6901
/// pointer string (`""` for empty or `#`). Returns `None` when the fragment is
/// malformed, lacks a leading `#`, contains unencoded reserved characters, or
/// decodes to an invalid JSON Pointer.
pub fn JsonPointer::decode_uri_fragment(fragment : StringView) -> String? {
  let fragment = fragment.to_owned()
  if fragment == "" || fragment == "#" {
    return Some("")
  }
  if !fragment.has_prefix("#") {
    return None
  }
  let encoded = fragment.unsafe_substring(start=1, end=fragment.length())
  guard json_pointer_percent_decode(encoded) is Some(pointer) else {
    return None
  }
  if !pointer.has_prefix("/") || json_pointer_has_bad_escape(pointer) {
    return None
  }
  Some(pointer)
}

///|
/// Parse a JSON Pointer URI fragment such as `#/users/a~1b`. The empty string
/// and `#` are the root. Returns `None` when the input does not start with
/// `#`, contains characters that require percent-encoding (including a raw
/// `#`), has malformed percent/UTF-8 escapes, or decodes to an invalid pointer.
pub fn JsonPointer::parse_uri_fragment(fragment : StringView) -> JsonPointer? {
  match JsonPointer::decode_uri_fragment(fragment) {
    None => None
    Some("") => Some(JsonPointer::root())
    Some(pointer) => Some({ tokens: json_pointer_split(pointer), })
  }
}
