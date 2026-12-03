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
/// Percent-encode a username or password with the WHATWG userinfo
/// percent-encode set: controls, space, `"#/:;<=>?@[\]^`{|}`, backtick and
/// non-ASCII are escaped; existing escapes are kept.
fn encode_userinfo(s : String) -> String {
  percent_encode(s, "!$%&'()*+,-._~")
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
  let username = encode_userinfo(username)
  let password = encode_userinfo(password)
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
/// (lower-cased otherwise) and checked for forbidden host code points; a
/// special-scheme host that ends in a number is parsed as IPv4 and
/// serialised as dotted decimal. input is only used in the error.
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
  if is_special_scheme(protocol) && host_ends_in_number(hostname) {
    match ipv4_parse(hostname) {
      Some(addr) => return addr
      None => raise InvalidUrl(input)
    }
  }
  hostname
}

///|
/// WHATWG IPv4 number parser for one dotted part: "0x"/"0X" hexadecimal,
/// a leading "0" octal, decimal otherwise ("0x" alone is 0). None when the
/// part has other characters; values past 2^32 are capped at 2^32 (enough
/// to reject them).
fn ipv4_number(part : StringView) -> Int64? {
  if part.is_empty() {
    return None
  }
  let (radix, digits) = if part.has_prefix("0x") || part.has_prefix("0X") {
    (16L, part[2:])
  } else if part.length() >= 2 && part.has_prefix("0") {
    (8L, part[1:])
  } else {
    (10L, part)
  }
  let mut value = 0L
  for c in digits {
    let d = match c {
      '0'..<='9' => (c.to_int() - '0'.to_int()).to_int64()
      'a'..<='f' => (c.to_int() - 'a'.to_int() + 10).to_int64()
      'A'..<='F' => (c.to_int() - 'A'.to_int() + 10).to_int64()
      _ => return None
    }
    if d >= radix {
      return None
    }
    value = value * radix + d
    if value > 0x100000000L {
      value = 0x100000000L
    }
  }
  Some(value)
}

///|
/// The WHATWG "ends in a number" checker: the last label (ignoring one
/// trailing empty label) is all digits or a valid IPv4 number.
fn host_ends_in_number(host : String) -> Bool {
  let parts = host.split(".").to_array()
  if parts.last() is Some(last) && last.is_empty() {
    if parts.length() == 1 {
      return false
    }
    ignore(parts.pop())
  }
  guard parts.last() is Some(last) else { return false }
  if !last.is_empty() && last.iter().all(c => c >= '0' && c <= '9') {
    return true
  }
  ipv4_number(last) is Some(_)
}

///|
/// The WHATWG IPv4 parser, serialised as dotted decimal: up to four parts
/// (one trailing "." allowed), every part but the last at most 255, the
/// last filling the remaining bytes. "0x7f.1" is "127.0.0.1",
/// "0300.0250.0.01" is "192.168.0.1".
fn ipv4_parse(host : String) -> String? {
  let parts = host.split(".").to_array()
  if parts.last() is Some(last) && last.is_empty() && parts.length() > 1 {
    ignore(parts.pop())
  }
  if parts.length() > 4 {
    return None
  }
  let numbers : Array[Int64] = []
  for part in parts {
    guard ipv4_number(part) is Some(n) else { return None }
    numbers.push(n)
  }
  let count = numbers.length()
  for i in 0..<(count - 1) {
    if numbers[i] > 255L {
      return None
    }
  }
  let last = numbers[count - 1]
  if last >= 1L << (8 * (5 - count)) {
    return None
  }
  let mut addr = last
  for i in 0..<(count - 1) {
    addr = addr + (numbers[i] << (8 * (3 - i)))
  }
  Some(
    "\{(addr >> 24) & 255L}.\{(addr >> 16) & 255L}.\{(addr >> 8) & 255L}.\{addr & 255L}",
  )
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
