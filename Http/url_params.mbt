/// - **Overlay**: builder-values — Ordered URL query and form parameters (Effect UrlParams).

///|
/// Ordered list of URL query (or form) parameters that keeps duplicates
/// (Effect UrlParams). Every update returns a new value.
#derive(Eq, @debug.Debug)
pub struct UrlParams {
  priv params : Array[(String, String)]
}

///|
/// Parameters from key/value pairs, kept in order.
#alias(from_input)
pub fn UrlParams::make(params : ArrayView[(String, String)]) -> UrlParams {
  { params: params.to_owned(), }
}

///|
/// No parameters.
pub fn UrlParams::empty() -> UrlParams {
  { params: [], }
}

///|
/// Parse a query string ("a=1&b=2", with or without a leading "?").
/// Decoded like WHATWG `URLSearchParams` (what Effect's UrlParams are built from): "+" is
/// a space, "%XX" a byte, a malformed "%" is kept literally, and invalid UTF-8 becomes U+FFFD.
#alias(parse)
pub fn UrlParams::from_string(query : String) -> UrlParams {
  let query = match query.strip_prefix("?") {
    Some(rest) => rest.to_owned()
    None => query
  }
  let params : Array[(String, String)] = []
  for part in query.split("&") {
    let part = part.to_owned()
    if part == "" {
      continue
    }
    match part.split_once("=") {
      Some((k, v)) =>
        params.push(
          (
            form_urlencoded_decode(k.to_owned()),
            form_urlencoded_decode(v.to_owned()),
          ),
        )
      None => params.push((form_urlencoded_decode(part), ""))
    }
  }
  { params, }
}

///|
/// Every value stored under key, in order.
pub fn UrlParams::get_all(self : UrlParams, key : String) -> Array[String] {
  self.params.filter(p => p.0 == key).map(p => p.1)
}

///|
/// First value stored under key.
pub fn UrlParams::get_first(self : UrlParams, key : String) -> String? {
  for p in self.params {
    if p.0 == key {
      return Some(p.1)
    }
  }
  None
}

///|
/// Last value stored under key.
pub fn UrlParams::get_last(self : UrlParams, key : String) -> String? {
  let mut out : String? = None
  for p in self.params {
    if p.0 == key {
      out = Some(p.1)
    }
  }
  out
}

///|
/// Replace every value of key by a single value, appended at the end.
pub fn UrlParams::set(
  self : UrlParams,
  key : String,
  value : String,
) -> UrlParams {
  let params = self.params.filter(p => p.0 != key)
  params.push((key, value))
  { params, }
}

///|
/// Set all pairs of input: input comes first, followed by the existing
/// parameters whose key is not in input.
pub fn UrlParams::set_all(
  self : UrlParams,
  input : ArrayView[(String, String)],
) -> UrlParams {
  let params = input.to_owned()
  for p in self.params {
    if !input.iter().any(q => q.0 == p.0) {
      params.push(p)
    }
  }
  { params, }
}

///|
/// Append one pair, keeping existing values of the same key.
pub fn UrlParams::append(
  self : UrlParams,
  key : String,
  value : String,
) -> UrlParams {
  let params = self.params.copy()
  params.push((key, value))
  { params, }
}

///|
/// Append all pairs of input.
pub fn UrlParams::append_all(
  self : UrlParams,
  input : ArrayView[(String, String)],
) -> UrlParams {
  let params = self.params.copy()
  for p in input {
    params.push(p)
  }
  { params, }
}

///|
/// Remove every value of key.
pub fn UrlParams::remove(self : UrlParams, key : String) -> UrlParams {
  { params: self.params.filter(p => p.0 != key), }
}

///|
/// Rewrite the underlying pair list.
pub fn UrlParams::transform(
  self : UrlParams,
  f : (Array[(String, String)]) -> Array[(String, String)],
) -> UrlParams {
  { params: f(self.params.copy()), }
}

///|
/// Whether there are no parameters.
pub fn UrlParams::is_empty(self : UrlParams) -> Bool {
  self.params.is_empty()
}

///|
/// The pairs in order.
pub fn UrlParams::to_array(self : UrlParams) -> Array[(String, String)] {
  self.params.copy()
}

///|
/// Group values by key, keeping first-seen key order.
#alias(to_readonly_record)
pub fn UrlParams::to_record(self : UrlParams) -> Map[String, Array[String]] {
  let out : Map[String, Array[String]] = Map([])
  for p in self.params {
    match out.get(p.0) {
      Some(values) => values.push(p.1)
      None => out[p.0] = [p.1]
    }
  }
  out
}

///|
/// Serialise as application/x-www-form-urlencoded (no leading "?").
pub fn UrlParams::to_string(self : UrlParams) -> String {
  self.params.map(p => "\{form_encode(p.0)}=\{form_encode(p.1)}").join("&")
}

///|
pub impl Show for UrlParams with fn output(self, logger) {
  logger.write_string(UrlParams::to_string(self))
}

///|
/// Query parameter names whose values are redacted by default in logged URLs.
pub fn UrlParams::default_redacted_names() -> Array[String] {
  [
    "X-Amz-Signature", "X-Amz-Credential", "X-Amz-Security-Token", "AWSAccessKeyId",
    "Signature", "sig", "X-Goog-Signature",
  ]
}

///|
/// Whether name equals (ignoring ASCII case) one of patterns.
pub fn UrlParams::is_redacted_name(
  name : String,
  patterns : ArrayView[String],
) -> Bool {
  Headers::is_redacted_name(name, patterns)
}

///|
/// Copy where the value of every parameter listed in names is replaced by "<redacted>".
pub fn UrlParams::redact(
  self : UrlParams,
  names : ArrayView[String],
) -> UrlParams {
  {
    params: self.params.map(p => {
      if Headers::is_redacted_name(p.0, names) {
        (p.0, "<redacted>")
      } else {
        p
      }
    }),
  }
}

///|
fn redact_userinfo(url : String) -> String {
  let chars = url.to_array()
  let norm : Array[Char] = []
  let offsets : Array[Int32] = []
  for i = 0; i < chars.length(); i = i + 1 {
    let c = chars[i]
    let code = c.to_int()
    if code == 9 || code == 10 || code == 13 || (norm.is_empty() && code <= 32) {
      continue
    }
    norm.push(c)
    offsets.push(i)
  }
  let nlen = norm.length()
  if nlen == 0 {
    return url
  }
  let mut start = -1
  let mut special = false
  if norm[0] == '/' || norm[0] == '\\' {
    let mut j = 0
    while j < nlen && (norm[j] == '/' || norm[j] == '\\') {
      j = j + 1
    }
    if j >= 2 {
      start = j
      special = true
    }
  } else if norm[0].is_ascii_alphabetic() {
    let mut j = 1
    while j < nlen &&
          (
            is_alnum(norm[j]) ||
            norm[j] == '+' ||
            norm[j] == '.' ||
            norm[j] == '-'
          ) {
      j = j + 1
    }
    if j < nlen && norm[j] == ':' {
      let scheme = slice_chars(norm, 0, j).to_lower()
      let is_special = scheme == "http" ||
        scheme == "https" ||
        scheme == "ftp" ||
        scheme == "ws" ||
        scheme == "wss"
      if is_special {
        let mut k = j + 1
        while k < nlen && (norm[k] == '/' || norm[k] == '\\') {
          k = k + 1
        }
        start = k
        special = true
      } else if j + 2 < nlen && norm[j + 1] == '/' && norm[j + 2] == '/' {
        start = j + 3
        special = false
      }
    }
  }
  if start < 0 || start >= nlen {
    return url
  }
  let mut end = nlen
  for k = start; k < nlen; k = k + 1 {
    let c = norm[k]
    if c == '/' || c == '?' || c == '#' || (special && c == '\\') {
      end = k
      break
    }
  }
  let mut last_at = -1
  for k = start; k < end; k = k + 1 {
    if norm[k] == '@' {
      last_at = k
    }
  }
  if last_at < 0 {
    return url
  }
  slice_chars(chars, 0, offsets[start]) +
  "REDACTED:REDACTED" +
  slice_chars(chars, offsets[last_at], chars.length())
}

///|
/// Redact a URL string for logging: userinfo becomes "REDACTED:REDACTED" and
/// the value of every query parameter listed in names (default:
/// default_redacted_names) becomes "REDACTED". Everything else is kept verbatim.
pub fn UrlParams::redact_url(
  url : String,
  names? : ArrayView[String],
) -> String {
  let defaults = UrlParams::default_redacted_names()
  let names = match names {
    Some(n) => n
    None => defaults[:]
  }
  let mut url = url
  if url.contains("@") {
    url = redact_userinfo(url)
  }
  guard url.find("?") is Some(q) else { return url }
  if names.length() == 0 {
    return url
  }
  let hash = url.find("#")
  if hash is Some(h) && h < q {
    return url
  }
  let query_end = match hash {
    Some(h) => h
    None => url.length()
  }
  let query = sub(url, q + 1, query_end)
  let parts = query
    .split("&")
    .map(part => {
      let part = part.to_owned()
      match part.split_once("=") {
        Some((k, _)) =>
          if Headers::is_redacted_name(
              percent_decode_or_self(k.to_owned(), plus_space=true),
              names,
            ) {
            "\{k}=REDACTED"
          } else {
            part
          }
        None => part
      }
    })
    .collect()
  sub(url, 0, q + 1) + parts.join("&") + sub(url, query_end, url.length())
}
