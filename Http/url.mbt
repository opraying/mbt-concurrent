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
/// - port is empty when it is absent or the default of the scheme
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
  let mut hostname = hostname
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
  if hostname.has_prefix("[") {
    let inner = sub(hostname, 1, hostname.length() - 1)
    if inner == "" || !inner.contains_char(':') {
      raise InvalidUrl(input)
    }
    for c in inner {
      if !(hex_value(c) is Some(_) || c == ':' || c == '.') {
        raise InvalidUrl(input)
      }
    }
  } else {
    if hostname.contains_char('%') {
      match percent_decode(hostname) {
        Some(decoded) => hostname = decoded
        None => raise InvalidUrl(input)
      }
      if hostname == "" {
        raise InvalidUrl(input)
      }
    }
    for c in hostname {
      let code = c.to_int()
      if code <= 0x20 || code == 0x7f || "%#/:<>?@[\\]^|".contains_char(c) {
        raise InvalidUrl(input)
      }
    }
  }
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
  (username, password, hostname.to_lower(), port)
}

///|
/// Split "path?search#hash" into its three parts (search/hash keep their sigils).
fn split_path(rest : String) -> (String, String, String) {
  let (before_hash, hash) = match rest.find("#") {
    Some(h) => (sub(rest, 0, h), sub(rest, h, rest.length()))
    None => (rest, "")
  }
  let (path, search) = match before_hash.find("?") {
    Some(q) =>
      (sub(before_hash, 0, q), sub(before_hash, q, before_hash.length()))
    None => (before_hash, "")
  }
  (
    path,
    if search == "?" {
      ""
    } else {
      encode_search(search)
    },
    if hash == "#" {
      ""
    } else {
      encode_hash(hash)
    },
  )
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
        let (path, search, hash) = split_path(
          slice_chars(after_chars, end, after_chars.length()),
        )
        {
          protocol,
          username,
          password,
          hostname,
          port,
          pathname: remove_dot_segments(encode_path(path)),
          search,
          hash,
        }
      } else if protocol == "http:" || protocol == "https:" {
        raise InvalidUrl(input)
      } else {
        // opaque path (mailto:, data:, ...)
        let (path, search, hash) = split_path(rest)
        {
          protocol,
          username: "",
          password: "",
          hostname: "",
          port: "",
          pathname: path,
          search,
          hash,
        }
      }
    }
    None => {
      guard base is Some(base) else { raise InvalidUrl(input) }
      if trimmed.has_prefix("//") {
        return Url::from_string(base.protocol + trimmed)
      }
      let (path, search, hash) = split_path(trimmed)
      if path == "" {
        return {
          ..base,
          search: if search == "" && !trimmed.has_prefix("?") {
            base.search
          } else {
            search
          },
          hash,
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
        search,
        hash,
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
  sb.write_string(self.hash)
  sb.to_string()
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
/// Replace the fragment; a leading "#" is optional, "" removes it. Characters
/// outside the WHATWG fragment set are percent-encoded.
pub fn Url::set_hash(self : Url, hash : String) -> Url {
  let hash = strip_tab_newline(hash)
  let hash = if hash == "" || hash == "#" {
    ""
  } else if hash.has_prefix("#") {
    encode_hash(hash)
  } else {
    encode_hash("#" + hash)
  }
  { ..self, hash, }
}

///|
/// Replace hostname and port from "host" or "host:port".
pub fn Url::set_host(self : Url, host : String) -> Url raise UrlError {
  let (_, _, hostname, port) = parse_authority(host, self.protocol, host)
  { ..self, hostname, port, }
}

///|
/// Replace the hostname, keeping the port.
pub fn Url::set_hostname(self : Url, hostname : String) -> Url {
  { ..self, hostname: hostname.to_lower(), }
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
/// Replace the query string; a leading "?" is optional, "" removes it.
/// Characters outside the WHATWG query set are percent-encoded.
pub fn Url::set_search(self : Url, search : String) -> Url {
  let search = strip_tab_newline(search)
  let search = if search == "" || search == "?" {
    ""
  } else if search.has_prefix("?") {
    encode_search(search)
  } else {
    encode_search("?" + search)
  }
  { ..self, search, }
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
