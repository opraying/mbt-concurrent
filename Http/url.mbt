/// - **Overlay**: builder-values — RFC 3986 / WHATWG URL parser and immutable builder (Effect Url).

///|
/// Failure to parse a URL.
#derive(Eq, @debug.Debug)
pub(all) suberror UrlError {
  InvalidUrl(String)
}

///|
/// A parsed absolute URL with WHATWG-style components (Effect Url operates on
/// the platform URL; this is the pure MoonBit counterpart).
///
/// - protocol includes the trailing colon ("https:")
/// - search is empty or starts with "?"; hash is empty or starts with "#"
///   (the WHATWG `search` / `hash` getters). As in WHATWG URL, an
///   empty-but-present query or fragment ("https://a.b/?", "https://a.b/#")
///   also has an empty search / hash but is kept and serialised with its
///   sigil; use `Url::query` / `Url::fragment` to tell it apart from an
///   absent one.
/// - port is empty when it is absent or the default of the scheme
/// - for special schemes (http, https, ws, wss, ftp, file) the hostname is in
///   ASCII form: internationalised names are converted with
///   `domain_to_ascii` (punycode, "xn--" labels)
#derive(Eq, @debug.Debug)
pub struct Url {
  protocol : String
  username : String
  password : String
  hostname : String
  port : String
  pathname : String
  search : String
  hash : String
  // true only when search == "" and the query is present but empty
  priv empty_query : Bool
  // true only when hash == "" and the fragment is present but empty
  priv empty_fragment : Bool
}

///|
/// Whether the scheme is one of the WHATWG special schemes.
fn is_special_scheme(protocol : String) -> Bool {
  match protocol {
    "http:" | "https:" | "ws:" | "wss:" | "ftp:" | "file:" => true
    _ => false
  }
}

///|
fn default_port(protocol : String) -> String {
  match protocol {
    "http:" | "ws:" => "80"
    "https:" | "wss:" => "443"
    "ftp:" => "21"
    _ => ""
  }
}

///|
fn scheme_end(chars : Array[Char]) -> Int32? {
  if chars.length() == 0 || !chars[0].is_ascii_alphabetic() {
    return None
  }
  for i = 1; i < chars.length(); i = i + 1 {
    let c = chars[i]
    if c == ':' {
      return Some(i)
    }
    if !(is_alnum(c) || c == '+' || c == '-' || c == '.') {
      return None
    }
  }
  None
}

///|
/// Remove "." and ".." segments (RFC 3986 5.2.4).
fn remove_dot_segments(path : String) -> String {
  let out : Array[String] = []
  let segments = split_str(path, "/")
  for i = 0; i < segments.length(); i = i + 1 {
    let seg = segments[i]
    let last = i == segments.length() - 1
    if seg == "." {
      if last {
        out.push("")
      }
    } else if seg == ".." {
      if out.length() > 1 {
        ignore(out.pop())
      }
      if last {
        out.push("")
      }
    } else {
      out.push(seg)
    }
  }
  let joined = out.join("/")
  if joined.has_prefix("/") {
    joined
  } else {
    "/" + joined
  }
}

///|
fn encode_path(path : String) -> String {
  percent_encode(path, "-._~!$&'()*+,;=:@/%")
}

///|
/// Percent-encode a query string ("?..." kept) with the WHATWG special-query
/// percent-encode set: controls, space, `"`, `#`, `<`, `>`, `'` and
/// non-ASCII are escaped; existing escapes are kept.
fn encode_search(search : String) -> String {
  percent_encode(search, "!$%&()*+,-./:;=?@[\\]^_`{|}~")
}

///|
/// Percent-encode a fragment ("#..." kept) with the WHATWG fragment
/// percent-encode set: controls, space, `"`, `<`, `>`, backtick and
/// non-ASCII are escaped; existing escapes are kept.
fn encode_hash(hash : String) -> String {
  percent_encode(hash, "!#$%&'()*+,-./:;=?@[\\]^_{|}~")
}

///|
/// Remove ASCII tab and newline characters anywhere in the input, as the
/// WHATWG URL parser does; this also prevents CR/LF from reaching the HTTP
/// request line (header injection).
fn strip_tab_newline(s : String) -> String {
  if !s.contains_char('\t') && !s.contains_char('\n') && !s.contains_char('\r') {
    return s
  }
  let sb = StringBuilder()
  for c in s {
    if c != '\t' && c != '\n' && c != '\r' {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn parse_authority(
  input : String,
  protocol : String,
  authority : String,
) -> (String, String, String, String) raise UrlError {
  let (userinfo, hostport) = match authority.rev_find("@") {
    Some(at) =>
      (sub(authority, 0, at), sub(authority, at + 1, authority.length()))
    None => ("", authority)
  }
  let (username, password) = match userinfo.find(":") {
    Some(c) => (sub(userinfo, 0, c), sub(userinfo, c + 1, userinfo.length()))
    None => (userinfo, "")
  }
  let (hostname, port) = if hostport.has_prefix("[") {
    match hostport.find("]") {
      Some(close) => {
        let rest = sub(hostport, close + 1, hostport.length())
        if rest == "" {
          (sub(hostport, 0, close + 1), "")
        } else if rest.has_prefix(":") {
          (sub(hostport, 0, close + 1), sub(rest, 1, rest.length()))
        } else {
          raise InvalidUrl(input)
        }
      }
      None => raise InvalidUrl(input)
    }
  } else {
    match hostport.rev_find(":") {
      Some(c) => (sub(hostport, 0, c), sub(hostport, c + 1, hostport.length()))
      None => (hostport, "")
    }
  }
  if hostname == "" &&
    (
      protocol == "http:" ||
      protocol == "https:" ||
      protocol == "ws:" ||
      protocol == "wss:" ||
      protocol == "ftp:"
    ) {
    raise InvalidUrl(input)
  }
  let hostname = parse_host(input, protocol, hostname)
  let port = if port == "" {
    ""
  } else {
    match parse_digits(port) {
      Some(n) if n <= 65535L => {
        let p = n.to_string()
        if p == default_port(protocol) {
          ""
        } else {
          p
        }
      }
      _ => raise InvalidUrl(input)
    }
  }
  (username, password, hostname, port)
}

///|
/// Parse a host (without port): an IPv6 literal in brackets, or a domain that
/// is percent-decoded, converted with `domain_to_ascii` for special schemes
/// (lower-cased otherwise) and checked for forbidden host code points.
/// input is only used in the error.
fn parse_host(
  input : String,
  protocol : String,
  hostname : String,
) -> String raise UrlError {
  if hostname == "" {
    return ""
  }
  if hostname.has_prefix("[") {
    let inner = sub(hostname, 1, hostname.length() - 1)
    if !hostname.has_suffix("]") || inner == "" || !inner.contains_char(':') {
      raise InvalidUrl(input)
    }
    for c in inner {
      if !(hex_value(c) is Some(_) || c == ':' || c == '.') {
        raise InvalidUrl(input)
      }
    }
    return hostname.to_lower()
  }
  let mut hostname = hostname
  if hostname.contains_char('%') {
    match percent_decode(hostname) {
      Some(decoded) => hostname = decoded
      None => raise InvalidUrl(input)
    }
    if hostname == "" {
      raise InvalidUrl(input)
    }
  }
  let hostname = if is_special_scheme(protocol) {
    match domain_to_ascii(hostname) {
      Some(ascii) => ascii
      None => raise InvalidUrl(input)
    }
  } else {
    hostname.to_lower()
  }
  for c in hostname {
    let code = c.to_int()
    if code <= 0x20 || code == 0x7f || "%#/:<>?@[\\]^|".contains_char(c) {
      raise InvalidUrl(input)
    }
  }
  hostname
}

///|
/// Split "path?search#hash" into its three parts (search/hash keep their
/// sigils; an empty query or fragment is dropped).
fn split_path(rest : String) -> (String, String, String) {
  let parts = split_path_parts(rest)
  (parts.path, parts.search, parts.hash)
}

///|
/// "path?search#hash" split into its parts; search and hash keep their sigils
/// and are "" when absent or empty, the flags mark an empty-but-present query
/// or fragment.
priv struct PathParts {
  path : String
  search : String
  empty_query : Bool
  hash : String
  empty_fragment : Bool
}

///|
/// Split "path?search#hash" into its parts (search/hash percent-encoded).
fn split_path_parts(rest : String) -> PathParts {
  let (before_hash, hash) = match rest.find("#") {
    Some(h) => (sub(rest, 0, h), sub(rest, h, rest.length()))
    None => (rest, "")
  }
  let (path, search) = match before_hash.find("?") {
    Some(q) =>
      (sub(before_hash, 0, q), sub(before_hash, q, before_hash.length()))
    None => (before_hash, "")
  }
  {
    path,
    search: if search == "?" {
      ""
    } else {
      encode_search(search)
    },
    empty_query: search == "?",
    hash: if hash == "#" {
      ""
    } else {
      encode_hash(hash)
    },
    empty_fragment: hash == "#",
  }
}

///|
/// Parse an absolute URL, or a relative reference resolved against base.
/// Raises InvalidUrl when the input is relative and no base is given, or when
/// the authority is malformed. As in the WHATWG URL parser, ASCII tab and
/// newline characters are removed, and spaces, quotes, `<`, `>` and
/// non-ASCII characters in the path, query and fragment are percent-encoded.
pub fn Url::from_string(input : String, base? : Url) -> Url raise UrlError {
  let trimmed = strip_tab_newline(trim_str(input))
  let chars = trimmed.to_array()
  match scheme_end(chars) {
    Some(colon) => {
      let protocol = slice_chars(chars, 0, colon).to_lower() + ":"
      let rest = slice_chars(chars, colon + 1, chars.length())
      if rest.has_prefix("//") {
        let after = sub(rest, 2, rest.length())
        let after_chars = after.to_array()
        let mut end = after_chars.length()
        for i = 0; i < after_chars.length(); i = i + 1 {
          let c = after_chars[i]
          if c == '/' || c == '?' || c == '#' {
            end = i
            break
          }
        }
        let (username, password, hostname, port) = parse_authority(
          input,
          protocol,
          slice_chars(after_chars, 0, end),
        )
        let parts = split_path_parts(
          slice_chars(after_chars, end, after_chars.length()),
        )
        {
          protocol,
          username,
          password,
          hostname,
          port,
          pathname: remove_dot_segments(encode_path(parts.path)),
          search: parts.search,
          hash: parts.hash,
          empty_query: parts.empty_query,
          empty_fragment: parts.empty_fragment,
        }
      } else if protocol == "http:" || protocol == "https:" {
        raise InvalidUrl(input)
      } else {
        // opaque path (mailto:, data:, ...)
        let parts = split_path_parts(rest)
        {
          protocol,
          username: "",
          password: "",
          hostname: "",
          port: "",
          pathname: parts.path,
          search: parts.search,
          hash: parts.hash,
          empty_query: parts.empty_query,
          empty_fragment: parts.empty_fragment,
        }
      }
    }
    None => {
      guard base is Some(base) else { raise InvalidUrl(input) }
      if trimmed.has_prefix("//") {
        return Url::from_string(base.protocol + trimmed)
      }
      let parts = split_path_parts(trimmed)
      let path = parts.path
      if path == "" {
        // no "?" in the reference: keep the base query (and its empty flag)
        let keep_query = !trimmed.has_prefix("?")
        return {
          ..base,
          search: if keep_query {
            base.search
          } else {
            parts.search
          },
          empty_query: if keep_query {
            base.empty_query
          } else {
            parts.empty_query
          },
          hash: parts.hash,
          empty_fragment: parts.empty_fragment,
        }
      }
      let merged = if path.has_prefix("/") {
        path
      } else {
        match base.pathname.rev_find("/") {
          Some(slash) => sub(base.pathname, 0, slash + 1) + path
          None => "/" + path
        }
      }
      {
        ..base,
        pathname: remove_dot_segments(encode_path(merged)),
        search: parts.search,
        hash: parts.hash,
        empty_query: parts.empty_query,
        empty_fragment: parts.empty_fragment,
      }
    }
  }
}

///|
/// Build a URL from a string plus extra query parameters and an optional
/// fragment. params are appended to the query already present in url; hash
/// (without "#") replaces the fragment when given.
pub fn Url::make(
  url : String,
  params? : UrlParams,
  hash? : String,
  base? : Url,
) -> Url raise UrlError {
  let mut out = Url::from_string(url, base?)
  if params is Some(p) && !p.is_empty() {
    out = out.modify_url_params(existing => existing.append_all(p.to_array()[:]))
  }
  if hash is Some(h) {
    out = out.set_hash(h)
  }
  out
}

///|
/// Host with port when the port is not the scheme default ("example.com:8080").
pub fn Url::host(self : Url) -> String {
  if self.port == "" {
    self.hostname
  } else {
    "\{self.hostname}:\{self.port}"
  }
}

///|
/// Scheme, host and port ("https://example.com:8443"). As in the WHATWG URL
/// standard, URLs whose scheme has no tuple origin (`file:`, `mailto:`,
/// `data:`, ...) have the opaque origin `"null"`.
pub fn Url::origin(self : Url) -> String {
  match self.protocol {
    "http:" | "https:" | "ws:" | "wss:" | "ftp:" =>
      "\{self.protocol}//\{self.host()}"
    _ => "null"
  }
}

///|
/// Serialise the URL.
#alias(href)
pub fn Url::to_string(self : Url) -> String {
  let sb = StringBuilder()
  sb.write_string(self.protocol)
  if self.hostname != "" || self.protocol == "file:" {
    sb.write_string("//")
    if self.username != "" || self.password != "" {
      sb.write_string(self.username)
      if self.password != "" {
        sb.write_string(":\{self.password}")
      }
      sb.write_string("@")
    }
    sb.write_string(self.host())
  }
  sb.write_string(self.pathname)
  sb.write_string(self.search)
  if self.empty_query {
    sb.write_char('?')
  }
  sb.write_string(self.hash)
  if self.empty_fragment {
    sb.write_char('#')
  }
  sb.to_string()
}

///|
/// The query without its leading "?" (WHATWG URL's internal query): None
/// when the URL has no query, Some("") for an empty-but-present one
/// ("https://a.b/?"). The `search` field is "" in both of these cases.
pub fn Url::query(self : Url) -> String? {
  if self.search != "" {
    Some(sub(self.search, 1, self.search.length()))
  } else if self.empty_query {
    Some("")
  } else {
    None
  }
}

///|
/// The fragment without its leading "#" (WHATWG URL's internal fragment):
/// None when the URL has no fragment, Some("") for an empty-but-present one
/// ("https://a.b/#"). The `hash` field is "" in both of these cases.
pub fn Url::fragment(self : Url) -> String? {
  if self.hash != "" {
    Some(sub(self.hash, 1, self.hash.length()))
  } else if self.empty_fragment {
    Some("")
  } else {
    None
  }
}

///|
pub impl Show for Url with fn output(self, logger) {
  logger.write_string(Url::to_string(self))
}

///|
/// Apply f to a copy of the URL (Effect mutate; URLs are immutable values here).
pub fn Url::mutate(self : Url, f : (Url) -> Url) -> Url {
  f(self)
}

///|
/// Replace the fragment; a leading "#" is optional, "" removes it and "#"
/// sets an empty-but-present fragment (serialised as a trailing "#"), as the
/// WHATWG `hash` setter does. Characters outside the WHATWG fragment set are
/// percent-encoded.
pub fn Url::set_hash(self : Url, hash : String) -> Url {
  let hash = strip_tab_newline(hash)
  if hash == "" {
    return { ..self, hash: "", empty_fragment: false, }
  }
  let hash = if hash.has_prefix("#") {
    sub(hash, 1, hash.length())
  } else {
    hash
  }
  if hash == "" {
    { ..self, hash: "", empty_fragment: true, }
  } else {
    { ..self, hash: encode_hash("#" + hash), empty_fragment: false, }
  }
}

///|
/// Replace hostname and port from "host" or "host:port".
pub fn Url::set_host(self : Url, host : String) -> Url raise UrlError {
  let (_, _, hostname, port) = parse_authority(host, self.protocol, host)
  { ..self, hostname, port, }
}

///|
/// Replace the hostname, keeping the port. Like the WHATWG `hostname`
/// setter, the value is parsed as a host (percent-decoded and, for special
/// schemes, converted with `domain_to_ascii`); when it is not a valid host
/// (or contains a ":" port separator) the URL is returned unchanged.
pub fn Url::set_hostname(self : Url, hostname : String) -> Url {
  let hostname = strip_tab_newline(hostname)
  if !hostname.has_prefix("[") && hostname.contains_char(':') {
    return self
  }
  let parsed = parse_host(hostname, self.protocol, hostname) catch {
    _ => return self
  }
  if parsed == "" &&
    is_special_scheme(self.protocol) &&
    self.protocol != "file:" {
    return self
  }
  { ..self, hostname: parsed, }
}

///|
/// Replace the whole URL by parsing href.
pub fn Url::set_href(self : Url, href : String) -> Url raise UrlError {
  ignore(self)
  Url::from_string(href)
}

///|
/// Replace the password.
pub fn Url::set_password(self : Url, password : String) -> Url {
  { ..self, password, }
}

///|
/// Replace the path; a leading "/" is added when missing.
pub fn Url::set_pathname(self : Url, pathname : String) -> Url {
  let pathname = strip_tab_newline(pathname)
  let pathname = if pathname.has_prefix("/") {
    pathname
  } else {
    "/" + pathname
  }
  { ..self, pathname: encode_path(pathname), }
}

///|
/// Replace the port; "" or the scheme default clears it.
pub fn Url::set_port(self : Url, port : String) -> Url raise UrlError {
  if port == "" || port == default_port(self.protocol) {
    return { ..self, port: "", }
  }
  match parse_digits(port) {
    Some(n) if n <= 65535L => { ..self, port: n.to_string(), }
    _ => raise InvalidUrl("port \{port}")
  }
}

///|
/// Replace the scheme; a trailing ":" is optional.
pub fn Url::set_protocol(self : Url, protocol : String) -> Url {
  let protocol = protocol.to_lower()
  let protocol = if protocol.has_suffix(":") {
    protocol
  } else {
    protocol + ":"
  }
  let port = if self.port == default_port(protocol) { "" } else { self.port }
  { ..self, protocol, port, }
}

///|
/// Replace the query string; a leading "?" is optional, "" removes it and "?"
/// sets an empty-but-present query (serialised as a trailing "?"), as the
/// WHATWG `search` setter does. Characters outside the WHATWG query set are
/// percent-encoded.
pub fn Url::set_search(self : Url, search : String) -> Url {
  let search = strip_tab_newline(search)
  if search == "" {
    return { ..self, search: "", empty_query: false, }
  }
  let search = if search.has_prefix("?") {
    sub(search, 1, search.length())
  } else {
    search
  }
  if search == "" {
    { ..self, search: "", empty_query: true, }
  } else {
    { ..self, search: encode_search("?" + search), empty_query: false, }
  }
}

///|
/// Replace the username.
pub fn Url::set_username(self : Url, username : String) -> Url {
  { ..self, username, }
}

///|
/// Query parameters of the URL.
pub fn Url::url_params(self : Url) -> UrlParams {
  UrlParams::from_string(self.search)
}

///|
/// Replace the query string by params.
pub fn Url::set_url_params(self : Url, params : UrlParams) -> Url {
  self.set_search(UrlParams::to_string(params))
}

///|
/// Rewrite the query parameters with f.
pub fn Url::modify_url_params(self : Url, f : (UrlParams) -> UrlParams) -> Url {
  self.set_url_params(f(self.url_params()))
}

// ---------------------------------------------------------------------------
// IDNA: WHATWG "domain to ASCII" (UTS #46 non-transitional) and RFC 3492
// Punycode.

///|
let punycode_base : Int64 = 36L

///|
let punycode_tmin : Int64 = 1L

///|
let punycode_tmax : Int64 = 26L

///|
let punycode_skew : Int64 = 38L

///|
let punycode_damp : Int64 = 700L

///|
/// RFC 3492 maxint: every intermediate value must fit in 31 bits.
let punycode_maxint : Int64 = 0x7FFFFFFFL

///|
/// RFC 3492 section 6.1 bias adaptation.
fn punycode_adapt(delta : Int64, numpoints : Int64, first : Bool) -> Int64 {
  let mut delta = if first { delta / punycode_damp } else { delta / 2L }
  delta = delta + delta / numpoints
  let mut k = 0L
  while delta > (punycode_base - punycode_tmin) * punycode_tmax / 2L {
    delta = delta / (punycode_base - punycode_tmin)
    k = k + punycode_base
  }
  k + (punycode_base - punycode_tmin + 1L) * delta / (delta + punycode_skew)
}

///|
/// Threshold t for digit position k (RFC 3492 section 6.2 / 6.3).
fn punycode_threshold(k : Int64, bias : Int64) -> Int64 {
  if k <= bias {
    punycode_tmin
  } else if k >= bias + punycode_tmax {
    punycode_tmax
  } else {
    k - bias
  }
}

///|
/// Digit value 0..35 as a lower-case basic code point (a-z, 0-9).
fn punycode_digit(d : Int64) -> Char {
  let d = d.to_int()
  if d < 26 {
    (d + 'a'.to_int()).unsafe_to_char()
  } else {
    (d - 26 + '0'.to_int()).unsafe_to_char()
  }
}

///|
/// Value of a basic code point used as a digit (case-insensitive).
fn punycode_digit_value(c : Char) -> Int64? {
  if c >= 'a' && c <= 'z' {
    Some((c.to_int() - 'a'.to_int()).to_int64())
  } else if c >= 'A' && c <= 'Z' {
    Some((c.to_int() - 'A'.to_int()).to_int64())
  } else if c >= '0' && c <= '9' {
    Some((c.to_int() - '0'.to_int() + 26).to_int64())
  } else {
    None
  }
}

///|
/// Encode a string with RFC 3492 Punycode (no "xn--" prefix): the basic
/// (ASCII) code points are copied in order (case preserved), followed by "-"
/// when there are any, then the deltas for the other code points as lower-case
/// base-36 digits. For example "bücher" encodes to "bcher-kva" and
/// "3年B組金八先生" to "3B-ww4c5e180e575a65lsy2b". None when the input is too
/// long for 31-bit arithmetic (RFC 3492 overflow).
pub fn punycode_encode(input : String) -> String? {
  let cps : Array[Int64] = []
  for c in input {
    cps.push(c.to_int().to_int64())
  }
  let out = StringBuilder()
  let mut b = 0L
  for cp in cps {
    if cp < 0x80L {
      out.write_char(cp.to_int().unsafe_to_char())
      b = b + 1L
    }
  }
  let total = cps.length().to_int64()
  let mut h = b
  if b > 0L {
    out.write_char('-')
  }
  let mut n = 0x80L
  let mut delta = 0L
  let mut bias = 72L
  while h < total {
    let mut m = punycode_maxint
    for cp in cps {
      if cp >= n && cp < m {
        m = cp
      }
    }
    if m - n > (punycode_maxint - delta) / (h + 1L) {
      return None
    }
    delta = delta + (m - n) * (h + 1L)
    n = m
    for cp in cps {
      if cp < n {
        delta = delta + 1L
        if delta > punycode_maxint {
          return None
        }
      }
      if cp == n {
        let mut q = delta
        let mut k = punycode_base
        while true {
          let t = punycode_threshold(k, bias)
          if q < t {
            break
          }
          out.write_char(punycode_digit(t + (q - t) % (punycode_base - t)))
          q = (q - t) / (punycode_base - t)
          k = k + punycode_base
        }
        out.write_char(punycode_digit(q))
        bias = punycode_adapt(delta, h + 1L, h == b)
        delta = 0L
        h = h + 1L
      }
    }
    delta = delta + 1L
    n = n + 1L
  }
  Some(out.to_string())
}

///|
/// Decode an RFC 3492 Punycode string (no "xn--" prefix): the code points
/// before the last "-" are copied (they must be ASCII), the rest are
/// case-insensitive base-36 digits. For example "bcher-kva" decodes to
/// "bücher". None when the input is malformed: a non-ASCII basic code point,
/// an invalid or truncated digit sequence, 31-bit overflow, or a decoded value
/// that is a surrogate or above U+10FFFF.
pub fn punycode_decode(input : String) -> String? {
  let chars = input.to_array()
  let mut basic = 0
  for i = chars.length() - 1; i >= 0; i = i - 1 {
    if chars[i] == '-' {
      basic = i
      break
    }
  }
  let output : Array[Char] = []
  for j = 0; j < basic; j = j + 1 {
    if chars[j].to_int() >= 0x80 {
      return None
    }
    output.push(chars[j])
  }
  let mut n = 0x80L
  let mut i = 0L
  let mut bias = 72L
  let mut pos = if basic > 0 { basic + 1 } else { 0 }
  while pos < chars.length() {
    let oldi = i
    let mut w = 1L
    let mut k = punycode_base
    while true {
      if pos >= chars.length() {
        return None
      }
      guard punycode_digit_value(chars[pos]) is Some(digit) else { return None }
      pos = pos + 1
      if digit > (punycode_maxint - i) / w {
        return None
      }
      i = i + digit * w
      let t = punycode_threshold(k, bias)
      if digit < t {
        break
      }
      if w > punycode_maxint / (punycode_base - t) {
        return None
      }
      w = w * (punycode_base - t)
      k = k + punycode_base
    }
    let len = output.length().to_int64() + 1L
    bias = punycode_adapt(i - oldi, len, oldi == 0L)
    if i / len > punycode_maxint - n {
      return None
    }
    n = n + i / len
    i = i % len
    if n > 0x10FFFFL || (n >= 0xD800L && n <= 0xDFFFL) {
      return None
    }
    output.insert(i.to_int(), n.to_int().unsafe_to_char())
    i = i + 1L
  }
  Some(String::from_array(output[:]))
}

///|
/// UTS #46 mapping of one code point (the implemented subset, see
/// `domain_to_ascii`), written to sb. Returns false when the code point is
/// disallowed (or maps to a space, which the WHATWG host parser rejects).
fn idna_map_char(c : Char, sb : StringBuilder) -> Bool {
  let cp = c.to_int()
  let put = (x : Int32) => sb.write_char(x.unsafe_to_char())
  if cp < 0x80 {
    sb.write_char(c.to_ascii_lowercase())
    return true
  }
  match cp {
    // C1 controls, no-break space, and Latin-1 compatibility characters that
    // map to a space + combining mark
    0x80..<=0xA0 | 0xA8 | 0xAF | 0xB4 | 0xB8 => return false
    // ignored (mapped to nothing)
    0xAD
    | 0x34F
    | 0x180B..<=0x180D
    | 0x180F
    | 0x200B
    | 0x2060..<=0x2064
    | 0xFE00..<=0xFE0F
    | 0xFEFF
    | 0x1BCA0..<=0x1BCA3
    | 0xE0100..<=0xE01EF => return true
    // spaces, bidi/format controls, Hangul fillers, specials, private use,
    // noncharacters, tags
    0x115F
    | 0x1160
    | 0x1680
    | 0x2000..<=0x200A
    | 0x200E..<=0x200F
    | 0x2028..<=0x202F
    | 0x205F
    | 0x2065..<=0x206F
    | 0x3000
    | 0x3164
    | 0xFFA0
    | 0xD800..<=0xF8FF
    | 0xFDD0..<=0xFDEF
    | 0xFFF0..<=0xFFFF
    | 0xE0000..<=0xE0FFF
    | 0xF0000..<=0x10FFFF => return false
    // full stops
    0x3002 | 0xFF0E | 0xFF61 => put(0x2E)
    0xAA => put(0x61)
    0xBA => put(0x6F)
    0xB2 => put(0x32)
    0xB3 => put(0x33)
    0xB9 => put(0x31)
    0xB5 => put(0x3BC)
    0xBC => sb.write_string("1\u{2044}4")
    0xBD => sb.write_string("1\u{2044}2")
    0xBE => sb.write_string("3\u{2044}4")
    0xC0..<=0xD6 | 0xD8..<=0xDE => put(cp + 0x20)
    // Latin Extended-A
    0x130 => sb.write_string("i\u{307}")
    0x132 | 0x133 => sb.write_string("ij")
    0x13F | 0x140 => sb.write_string("l\u{B7}")
    0x149 => sb.write_string("\u{2BC}n")
    0x178 => put(0xFF)
    0x17F => put(0x73)
    0x100..<=0x12F | 0x134..<=0x137 | 0x14A..<=0x177 if cp % 2 == 0 =>
      put(cp + 1)
    0x139..<=0x148 | 0x179..<=0x17E if cp % 2 == 1 => put(cp + 1)
    // Latin Extended-B: digraphs and the regular case pairs
    0x1C4..<=0x1C6 => sb.write_string("d\u{17E}")
    0x1C7..<=0x1C9 => sb.write_string("lj")
    0x1CA..<=0x1CC => sb.write_string("nj")
    0x1F1..<=0x1F3 => sb.write_string("dz")
    0x1CD..<=0x1DC if cp % 2 == 1 => put(cp + 1)
    0x1DE..<=0x1EF | 0x1F8..<=0x21F | 0x222..<=0x233 if cp % 2 == 0 =>
      put(cp + 1)
    0x1F4 => put(0x1F5)
    // Greek and Coptic (final sigma U+03C2 is a deviation: kept)
    0x386 => put(0x3AC)
    0x388..<=0x38A => put(cp + 0x25)
    0x38C => put(0x3CC)
    0x38E | 0x38F => put(cp + 0x3F)
    0x391..<=0x3A1 | 0x3A3..<=0x3AB => put(cp + 0x20)
    0x3D0 => put(0x3B2)
    0x3D1 | 0x3F4 => put(0x3B8)
    0x3D5 => put(0x3C6)
    0x3D6 => put(0x3C0)
    0x3F0 => put(0x3BA)
    0x3F1 => put(0x3C1)
    0x3F2 => put(0x3C3)
    0x3F5 => put(0x3B5)
    0x3D8..<=0x3EF if cp % 2 == 0 => put(cp + 1)
    // Cyrillic
    0x400..<=0x40F => put(cp + 0x50)
    0x410..<=0x42F => put(cp + 0x20)
    0x4C0 => put(0x4CF)
    0x460..<=0x481 | 0x48A..<=0x4BF | 0x4D0..<=0x52F if cp % 2 == 0 =>
      put(cp + 1)
    0x4C1..<=0x4CE if cp % 2 == 1 => put(cp + 1)
    // Armenian
    0x531..<=0x556 => put(cp + 0x30)
    0x587 => sb.write_string("\u{565}\u{582}")
    // Georgian (Asomtavruli and Mtavruli)
    0x10A0..<=0x10C5 | 0x10C7 | 0x10CD => put(cp + 0x1C60)
    0x1C90..<=0x1CBA | 0x1CBD..<=0x1CBF => put(cp - 0xBC0)
    // Latin Extended Additional
    0x1E9A => sb.write_string("a\u{2BE}")
    0x1E9B => put(0x1E61)
    0x1E9E => put(0xDF)
    0x1E00..<=0x1E95 | 0x1EA0..<=0x1EFF if cp % 2 == 0 => put(cp + 1)
    // Greek Extended: capitals without iota subscript
    0x1F08..<=0x1F0F
    | 0x1F18..<=0x1F1D
    | 0x1F28..<=0x1F2F
    | 0x1F38..<=0x1F3F
    | 0x1F48..<=0x1F4D
    | 0x1F59
    | 0x1F5B
    | 0x1F5D
    | 0x1F5F
    | 0x1F68..<=0x1F6F => put(cp - 8)
    // letterlike symbols
    0x2126 => put(0x3C9)
    0x212A => put(0x6B)
    0x212B => put(0xE5)
    // Roman numerals
    0x2160..<=0x217F => {
      let numerals = [
        "i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x", "xi", "xii",
        "l", "c", "d", "m",
      ]
      sb.write_string(numerals[(cp - 0x2160) % 16])
    }
    // circled digits and letters
    0x2460..<=0x2473 => sb.write_string((cp - 0x2460 + 1).to_string())
    0x24B6..<=0x24CF => put(cp - 0x24B6 + 0x61)
    0x24D0..<=0x24E9 => put(cp - 0x24D0 + 0x61)
    0x24EA => put(0x30)
    // Glagolitic
    0x2C00..<=0x2C2F => put(cp + 0x30)
    // Latin ligatures
    0xFB00 => sb.write_string("ff")
    0xFB01 => sb.write_string("fi")
    0xFB02 => sb.write_string("fl")
    0xFB03 => sb.write_string("ffi")
    0xFB04 => sb.write_string("ffl")
    0xFB05 | 0xFB06 => sb.write_string("st")
    // fullwidth ASCII
    0xFF01..<=0xFF5E =>
      sb.write_char((cp - 0xFEE0).unsafe_to_char().to_ascii_lowercase())
    // Deseret
    0x10400..<=0x10427 => put(cp + 0x28)
    _ => sb.write_char(c)
  }
  true
}

///|
/// Approximate General_Category=Mark test for the first code point of a
/// label (combining diacritics, Hebrew/Arabic points, Devanagari signs,
/// kana voicing marks, variation-like combining blocks).
fn idna_is_combining_mark(c : Char) -> Bool {
  match c.to_int() {
    0x300..<=0x36F
    | 0x483..<=0x489
    | 0x591..<=0x5BD
    | 0x5BF
    | 0x5C1..<=0x5C2
    | 0x5C4..<=0x5C5
    | 0x5C7
    | 0x610..<=0x61A
    | 0x64B..<=0x65F
    | 0x670
    | 0x6D6..<=0x6DC
    | 0x6DF..<=0x6E4
    | 0x6E7..<=0x6E8
    | 0x6EA..<=0x6ED
    | 0x900..<=0x903
    | 0x93A..<=0x93C
    | 0x93E..<=0x94F
    | 0x951..<=0x957
    | 0x962..<=0x963
    | 0x1AB0..<=0x1AFF
    | 0x1DC0..<=0x1DFF
    | 0x20D0..<=0x20FF
    | 0x3099..<=0x309A
    | 0xFE20..<=0xFE2F => true
    _ => false
  }
}

///|
/// Code points with canonical combining class 9 (virama), which allow a
/// following ZERO WIDTH (NON-)JOINER under CheckJoiners.
fn idna_is_virama(c : Char) -> Bool {
  match c.to_int() {
    0x94D
    | 0x9CD
    | 0xA4D
    | 0xACD
    | 0xB4D
    | 0xBCD
    | 0xC4D
    | 0xCCD
    | 0xD3B..<=0xD3C
    | 0xD4D
    | 0xDCA
    | 0xE3A
    | 0xEBA
    | 0xF84
    | 0x1039..<=0x103A
    | 0x1714..<=0x1715
    | 0x1734
    | 0x17D2
    | 0x1A60
    | 0x1B44
    | 0x1BAA..<=0x1BAB
    | 0x1BF2..<=0x1BF3
    | 0x2D7F
    | 0xA806
    | 0xA82C
    | 0xA8C4
    | 0xA953
    | 0xA9C0
    | 0xAAF6
    | 0xABED
    | 0x10A3F
    | 0x11046
    | 0x11070
    | 0x1107F
    | 0x110B9
    | 0x11133..<=0x11134
    | 0x111C0
    | 0x11235
    | 0x112EA
    | 0x1134D
    | 0x11442
    | 0x114C2
    | 0x115BF
    | 0x1163F
    | 0x116B6
    | 0x1172B
    | 0x11839
    | 0x1193D..<=0x1193E
    | 0x119E0
    | 0x11A34
    | 0x11A47
    | 0x11A99
    | 0x11C3F
    | 0x11D44..<=0x11D45
    | 0x11D97 => true
    _ => false
  }
}

///|
/// UTS #46 validity criteria (the implemented subset) for a label: it must
/// not start with a combining mark, and ZWNJ/ZWJ are only allowed right after
/// a virama (CheckJoiners; the ZWNJ joining-type rule is not implemented).
fn idna_valid_label(label : Array[Char]) -> Bool {
  if label.length() > 0 && idna_is_combining_mark(label[0]) {
    return false
  }
  for i, c in label {
    if c == '\u{200C}' || c == '\u{200D}' {
      if i == 0 || !idna_is_virama(label[i - 1]) {
        return false
      }
    }
  }
  true
}

///|
/// Convert a domain to its ASCII form as the WHATWG URL host parser does
/// ("domain to ASCII": UTS #46 ToASCII, non-transitional, CheckHyphens,
/// UseSTD3ASCIIRules and VerifyDnsLength off; Node's `url.domainToASCII`).
/// "例え.jp" becomes "xn--r8jz45g.jp", "Bücher.DE" becomes
/// "xn--bcher-kva.de"; None when the domain is invalid.
///
/// - An ASCII domain without "xn--" labels is just lower-cased.
/// - Otherwise each code point is mapped, the result is split into labels at
///   "." (U+3002, U+FF0E and U+FF61 are mapped to "." first), labels starting
///   with "xn--" must decode (`punycode_decode`) to a valid non-ASCII label
///   and are kept, and other non-ASCII labels are encoded with
///   `punycode_encode` and prefixed with "xn--". ß, ς, ZWJ and ZWNJ are kept
///   (non-transitional processing).
/// - Mapping subset: the full UTS #46 table is not embedded. Implemented are
///   ASCII lower-casing; simple lower-casing of Latin-1, Latin Extended-A/B,
///   Latin Extended Additional, Greek (and capitals of Greek Extended without
///   iota subscript), Cyrillic, Armenian, Georgian, Glagolitic and Deseret;
///   fullwidth ASCII, Latin ligatures, circled letters/digits, Roman numerals
///   and a few letterlike symbols; ignored code points (soft hyphen, ZWSP,
///   word joiner, variation selectors, BOM) are dropped; C1 controls, spaces,
///   bidi/format controls, private use, noncharacters and tags are rejected.
///   Other code points are passed through unchanged. No NFC normalisation is
///   done (input is expected to be NFC), CheckBidi is not applied, and
///   validity is limited to rejecting a leading combining mark and
///   ZWJ/ZWNJ that do not follow a virama.
/// - Unlike Node (ada), "xn--" labels in an otherwise ASCII domain are
///   verified, as the WHATWG URL standard requires ("xn--a" and "xn--" are
///   rejected).
pub fn domain_to_ascii(domain : String) -> String? {
  if domain.iter().all(c => c.to_int() < 0x80) {
    let lower = domain.to_lower()
    if !lower.has_prefix("xn--") && !lower.contains(".xn--") {
      return if lower == "" { None } else { Some(lower) }
    }
  }
  let mapped = StringBuilder()
  for c in domain {
    if !idna_map_char(c, mapped) {
      return None
    }
  }
  let mapped = mapped.to_string()
  let out : Array[String] = []
  for label in mapped.split(".") {
    let label = label.to_owned()
    if label.has_prefix("xn--") {
      if label.iter().any(c => c.to_int() >= 0x80) {
        return None
      }
      guard punycode_decode(sub(label, 4, label.length())) is Some(decoded) else {
        return None
      }
      if decoded.iter().all(c => c.to_int() < 0x80) {
        return None
      }
      // the decoded label must already be in mapped form
      let remapped = StringBuilder()
      for c in decoded {
        if !idna_map_char(c, remapped) {
          return None
        }
      }
      if remapped.to_string() != decoded ||
        decoded.contains_char('.') ||
        !idna_valid_label(decoded.to_array()) {
        return None
      }
      out.push(label)
    } else if label.iter().any(c => c.to_int() >= 0x80) {
      if !idna_valid_label(label.to_array()) {
        return None
      }
      guard punycode_encode(label) is Some(encoded) else { return None }
      out.push("xn--" + encoded)
    } else {
      out.push(label)
    }
  }
  let result = out.join(".")
  if result == "" {
    None
  } else {
    Some(result)
  }
}
