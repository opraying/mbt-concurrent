/// - **Overlay**: constructor-arg — Effect-v4 `WorkloadIdentity` token-exchange configuration and URL checks.

///|
/// Configuration for exchanging a workload identity token at a token URL
/// (Effect `WorkloadIdentity.make`).
#derive(Eq, @debug.Debug)
pub(all) struct WorkloadIdentity {
  token_url : String
  default_expires_in : @Concurrent.Duration?
}

///|
fn wi_is_ascii_alpha(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

///|
fn wi_lower(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    if c >= 'A' && c <= 'Z' {
      sb.write_char((c.to_int() + 32).unsafe_to_char())
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn wi_dec(t : String) -> Int32 {
  let mut v = 0
  for c in t {
    v = v * 10 + (c.to_int() - '0'.to_int())
  }
  v
}

///|
fn wi_hex(c : Char) -> Int32 {
  if c >= '0' && c <= '9' {
    c.to_int() - '0'.to_int()
  } else if c >= 'a' && c <= 'f' {
    c.to_int() - 'a'.to_int() + 10
  } else if c >= 'A' && c <= 'F' {
    c.to_int() - 'A'.to_int() + 10
  } else {
    -1
  }
}

///|
/// Percent-decode `s` into bytes (invalid escapes stay literal).
fn wi_percent_decode(s : String) -> Bytes {
  let out : Array[Byte] = []
  let chars = s.to_array()
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    let mut handled = false
    if c == '%' && i + 2 < chars.length() {
      let hi = wi_hex(chars[i + 1])
      let lo = wi_hex(chars[i + 2])
      if hi >= 0 && lo >= 0 {
        out.push((hi * 16 + lo).to_byte())
        i = i + 3
        handled = true
      }
    }
    if !handled {
      let code = c.to_int()
      if code < 0x80 {
        out.push(code.to_byte())
      } else if code < 0x800 {
        out.push((0xC0 | (code >> 6)).to_byte())
        out.push((0x80 | (code & 0x3F)).to_byte())
      } else if code < 0x10000 {
        out.push((0xE0 | (code >> 12)).to_byte())
        out.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
        out.push((0x80 | (code & 0x3F)).to_byte())
      } else {
        out.push((0xF0 | (code >> 18)).to_byte())
        out.push((0x80 | ((code >> 12) & 0x3F)).to_byte())
        out.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
        out.push((0x80 | (code & 0x3F)).to_byte())
      }
      i = i + 1
    }
  }
  Bytes::from_array(out)
}

///|
/// Parse one IPv4 number: decimal, `0x` hex, or octal.
/// `None` means "not a number"; `Some((false, _))` means invalid.
fn wi_ipv4_number(part : String) -> (Bool, UInt64)? {
  if part == "" {
    return None
  }
  let mut radix = 10
  let mut digits = part
  if part.has_prefix("0x") || part.has_prefix("0X") {
    radix = 16
    digits = part[2:].to_owned()
    if digits == "" {
      return Some((true, 0UL))
    }
  } else if part.length() >= 2 && part.has_prefix("0") {
    radix = 8
    digits = part[1:].to_owned()
  }
  let mut value = 0UL
  for c in digits {
    let d = if radix == 16 {
      wi_hex(c)
    } else if c >= '0' && c <= '9' {
      c.to_int() - '0'.to_int()
    } else {
      -1
    }
    if d < 0 || d >= radix {
      return None
    }
    value = value * radix.to_uint64() + d.to_uint64()
    if value > 0xFFFFFFFFUL {
      return Some((false, 0UL))
    }
  }
  Some((true, value))
}

///|
/// WHATWG IPv4 parser: `(true, Some(dotted))` for an IPv4 host,
/// `(true, None)` when the host is a domain, `(false, None)` on failure.
fn wi_parse_ipv4(host : String) -> (Bool, String?) {
  let parts = host.split(".").map(p => p.to_owned()).to_array()
  if parts.length() > 0 && parts[parts.length() - 1] == "" {
    ignore(parts.pop())
  }
  if parts.length() == 0 {
    return (true, None)
  }
  if parts.length() > 4 {
    if wi_ipv4_number(parts[parts.length() - 1]) is Some(_) {
      return (false, None)
    }
    return (true, None)
  }
  let numbers : Array[UInt64] = []
  for p in parts {
    match wi_ipv4_number(p) {
      None => return (true, None)
      Some((true, n)) => numbers.push(n)
      Some((false, _)) => return (false, None)
    }
  }
  let mut i = 0
  while i < numbers.length() - 1 {
    if numbers[i] > 255UL {
      return (false, None)
    }
    i = i + 1
  }
  let last_max = match numbers.length() {
    1 => 0xFFFFFFFFUL
    2 => 0xFFFFFFUL
    3 => 0xFFFFUL
    _ => 255UL
  }
  if numbers[numbers.length() - 1] > last_max {
    return (false, None)
  }
  let mut value = numbers[numbers.length() - 1]
  let mut j = 0
  while j < numbers.length() - 1 {
    value = value + (numbers[j] << (8 * (3 - j)))
    j = j + 1
  }
  let dotted = "\{(value >> 24) & 255UL}.\{(value >> 16) & 255UL}.\{(value >> 8) & 255UL}.\{value & 255UL}"
  (true, Some(dotted))
}

///|
fn wi_hex16(piece : String) -> Int32? {
  if piece == "" || piece.length() > 4 {
    return None
  }
  let mut v = 0
  for c in piece {
    let d = wi_hex(c)
    if d < 0 {
      return None
    }
    v = v * 16 + d
  }
  Some(v)
}

///|
fn wi_is_strict_dotted(s : String) -> Bool {
  let parts = s.split(".").to_array()
  if parts.length() != 4 {
    return false
  }
  for p in parts {
    let t = p.to_owned()
    if t == "" || t.length() > 3 {
      return false
    }
    if t.length() > 1 && t.has_prefix("0") {
      return false
    }
    for c in t {
      if !(c >= '0' && c <= '9') {
        return false
      }
    }
    if wi_dec(t) > 255 {
      return false
    }
  }
  true
}

///|
fn wi_hex_str(v : Int32) -> String {
  if v == 0 {
    return "0"
  }
  let digits = "0123456789abcdef"
  let mut n = v
  let chars : Array[Char] = []
  while n > 0 {
    chars.push(digits.get_char(n % 16).unwrap())
    n = n / 16
  }
  let sb = StringBuilder()
  let mut i = chars.length() - 1
  while i >= 0 {
    sb.write_char(chars[i])
    i = i - 1
  }
  sb.to_string()
}

///|
/// Canonical IPv6 text (longest zero run of 2+ compressed, lowercase hex).
fn wi_serialize_ipv6(pieces : Array[Int32]) -> String {
  let mut best_start = -1
  let mut best_len = 1
  let mut i = 0
  while i < 8 {
    if pieces[i] == 0 {
      let mut j = i
      while j < 8 && pieces[j] == 0 {
        j = j + 1
      }
      if j - i > best_len {
        best_start = i
        best_len = j - i
      }
      i = j
    } else {
      i = i + 1
    }
  }
  let out : Array[String] = []
  let mut k = 0
  while k < 8 {
    if k == best_start {
      if k == 0 {
        out.push("")
      }
      out.push("")
      k = k + best_len
      if k == 8 {
        out.push("")
      }
      continue
    }
    out.push(wi_hex_str(pieces[k]))
    k = k + 1
  }
  out.join(":")
}

///|
/// WHATWG IPv6 parser with compression, producing the canonical
/// `[...]` hostname. `None` on failure.
fn wi_parse_ipv6(inner : String) -> String? {
  if inner == "" {
    return None
  }
  let segments = inner.split(":").map(s => s.to_owned()).to_array()
  let n = segments.length()
  if n < 3 {
    return None
  }
  let head : Array[Int32] = []
  let tail : Array[Int32] = []
  let mut compressed = false
  let mut in_tail = false
  let mut i = 0
  while i < n {
    let seg = segments[i]
    if seg == "" {
      if i == 0 {
        if segments[1] != "" {
          return None
        }
        compressed = true
        in_tail = true
        i = 2
        continue
      }
      if i == n - 1 {
        if compressed {
          return None
        }
        compressed = true
        i = i + 1
        continue
      }
      if compressed {
        return None
      }
      compressed = true
      in_tail = true
      i = i + 1
      continue
    }
    if seg.contains(".") {
      if i != n - 1 || !wi_is_strict_dotted(seg) {
        return None
      }
      let octets = seg.split(".").map(x => x.to_owned()).to_array()
      let hi = wi_dec(octets[0]) * 256 + wi_dec(octets[1])
      let lo = wi_dec(octets[2]) * 256 + wi_dec(octets[3])
      if in_tail {
        tail.push(hi)
        tail.push(lo)
      } else {
        head.push(hi)
        head.push(lo)
      }
      i = i + 1
      continue
    }
    match wi_hex16(seg) {
      None => return None
      Some(v) => if in_tail { tail.push(v) } else { head.push(v) }
    }
    i = i + 1
  }
  let all : Array[Int32] = []
  for p in head {
    all.push(p)
  }
  if compressed {
    if head.length() + tail.length() >= 8 {
      return None
    }
    let mut k = head.length() + tail.length()
    while k < 8 {
      all.push(0)
      k = k + 1
    }
  }
  for t in tail {
    all.push(t)
  }
  if all.length() != 8 {
    return None
  }
  Some("[\{wi_serialize_ipv6(all)}]")
}

///|
/// Parse `token_url` with WHATWG rules and return
/// `(protocol, hostname)`, or `None` when it is not a valid URL. Only the
/// protocol and hostname matter for Effect's `checkTokenUrl`.
fn wi_parse_url(token_url : String) -> (String, String)? {
  let raw = token_url.to_array()
  let mut start = 0
  let mut end = raw.length()
  while start < end && raw[start].to_int() <= 0x20 {
    start = start + 1
  }
  while end > start && raw[end - 1].to_int() <= 0x20 {
    end = end - 1
  }
  let chars : Array[Char] = []
  let mut k = start
  while k < end {
    let c = raw[k]
    if c != '\t' && c != '\n' && c != '\r' {
      chars.push(c)
    }
    k = k + 1
  }
  if chars.length() == 0 || !wi_is_ascii_alpha(chars[0]) {
    return None
  }
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    if c == ':' {
      break
    }
    if !(wi_is_ascii_alpha(c) ||
      (c >= '0' && c <= '9') ||
      c == '+' ||
      c == '-' ||
      c == '.') {
      return None
    }
    i = i + 1
  }
  if i >= chars.length() {
    return None
  }
  let scheme = wi_lower(String::from_array(chars[:i]))
  let special = scheme == "http" ||
    scheme == "https" ||
    scheme == "ws" ||
    scheme == "wss" ||
    scheme == "ftp" ||
    scheme == "file"
  if !special {
    return Some((scheme + ":", ""))
  }
  let mut pos = i + 1
  while pos < chars.length() && (chars[pos] == '/' || chars[pos] == '\\') {
    pos = pos + 1
  }
  if scheme == "file" {
    return Some((scheme + ":", ""))
  }
  let mut a_end = pos
  while a_end < chars.length() &&
        chars[a_end] != '/' &&
        chars[a_end] != '\\' &&
        chars[a_end] != '?' &&
        chars[a_end] != '#' {
    a_end = a_end + 1
  }
  let mut h_start = pos
  let mut q = pos
  while q < a_end {
    if chars[q] == '@' {
      h_start = q + 1
    }
    q = q + 1
  }
  if h_start >= a_end {
    return None
  }
  let host_port = String::from_array(chars[h_start:a_end])
  let (host, port) = if host_port.has_prefix("[") {
    match host_port.find("]") {
      None => return None
      Some(idx) => {
        let rest = host_port[idx + 1:].to_owned()
        if rest != "" && !rest.has_prefix(":") {
          return None
        }
        (
          host_port[:idx + 1].to_owned(),
          if rest == "" {
            ""
          } else {
            rest[1:].to_owned()
          },
        )
      }
    }
  } else {
    match host_port.find(":") {
      None => (host_port, "")
      Some(idx) =>
        if host_port[idx + 1:].to_owned().contains(":") {
          return None
        } else {
          (host_port[:idx].to_owned(), host_port[idx + 1:].to_owned())
        }
    }
  }
  for c in port {
    if !(c >= '0' && c <= '9') {
      return None
    }
  }
  if port.length() > 6 {
    return None
  }
  if port != "" && wi_dec(port) > 65535 {
    return None
  }
  if host == "" {
    return None
  }
  if host.has_prefix("[") {
    if !host.has_suffix("]") {
      return None
    }
    let inner = host[1:host.length() - 1].to_owned()
    return wi_parse_ipv6(inner).map(h => (scheme + ":", h))
  }
  let decoded = @utf8.decode(wi_percent_decode(host)[:]) catch {
    _ => return None
  }
  for c in decoded {
    if c == ' ' ||
      c == '#' ||
      c == '/' ||
      c == ':' ||
      c == '<' ||
      c == '>' ||
      c == '?' ||
      c == '@' ||
      c == '[' ||
      c == '\\' ||
      c == ']' ||
      c == '^' ||
      c == '|' {
      return None
    }
  }
  let lowered = wi_lower(decoded)
  let (ok, v4) = wi_parse_ipv4(lowered)
  if !ok {
    return None
  }
  match v4 {
    Some(d) => Some((scheme + ":", d))
    None => Some((scheme + ":", lowered))
  }
}

///|
/// Validate a token-exchange URL like Effect `WorkloadIdentity` internal
/// `checkTokenUrl`: the URL must parse, `https` is accepted, and `http` is
/// accepted only for `localhost`, `127.0.0.1` or `[::1]`.
pub fn check_token_url(token_url : String) -> Unit raise AiError {
  match wi_parse_url(token_url) {
    None =>
      raise AiError::make(
        source="WorkloadIdentity",
        operation="make",
        reason=InvalidUserInputError(description="Invalid URL"),
      )
    Some((protocol, hostname)) =>
      if protocol == "https:" {
        ()
      } else if protocol == "http:" &&
        (
          hostname == "localhost" ||
          hostname == "127.0.0.1" ||
          hostname == "[::1]"
        ) {
        ()
      } else {
        raise AiError::make(
          source="WorkloadIdentity",
          operation="make",
          reason=InvalidUserInputError(
            description="Refusing to send an identity token to the non-https token URL \"\{token_url}\"",
          ),
        )
      }
  }
}

///|
/// Create a workload-identity exchange configuration (Effect
/// `WorkloadIdentity.make`). `default_expires_in` must be a positive finite
/// duration when set. HTTP exchange itself is performed by the caller with
/// `@Http.HttpClient`; this constructor only validates the configuration.
pub fn WorkloadIdentity::make(
  token_url~ : String,
  default_expires_in? : @Concurrent.Duration,
) -> WorkloadIdentity raise AiError {
  check_token_url(token_url)
  if default_expires_in is Some(d) {
    if d.to_millis().unwrap_or(0L) <= 0L {
      abort("\u{60}defaultExpiresIn\u{60} must be a positive finite duration")
    }
  }
  { token_url, default_expires_in, }
}

///|
/// Build a JSON token-exchange POST body that carries `identity_token`.
/// Callers attach this body to a `POST` of `token_url` (Effect
/// `exchangeRequest` helper).
pub fn WorkloadIdentity::exchange_body(
  self : WorkloadIdentity,
  identity_token : String,
) -> Json {
  ignore(self)
  Json::object({
    "grant_type": Json::string(
      "urn:ietf:params:oauth:grant-type:token-exchange",
    ),
    "subject_token": Json::string(identity_token),
    "subject_token_type": Json::string("urn:ietf:params:oauth:token-type:jwt"),
  })
}
