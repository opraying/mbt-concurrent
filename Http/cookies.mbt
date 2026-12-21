/// - **Overlay**: builder-values — HTTP Cookie and Cookies collection with RFC 6265 parsing and serialization.

///|
/// Reason a cookie could not be built or serialised.
#derive(Eq, @debug.Debug)
pub(all) suberror CookiesError {
  InvalidCookieName(String)
  InvalidCookieValue(String)
  InvalidCookieDomain(String)
  InvalidCookiePath(String)
  CookieInfinityMaxAge
}

///|
/// SameSite attribute of a cookie.
#derive(Eq, @debug.Debug)
pub(all) enum SameSite {
  Lax
  Strict
  /// SameSite=None (cross-site cookie; requires Secure in browsers).
  NoRestriction
}

///|
/// Priority attribute of a cookie.
#derive(Eq, @debug.Debug)
pub(all) enum CookiePriority {
  Low
  Medium
  High
}

///|
/// Attributes of a Set-Cookie header. expires is in epoch milliseconds.
#derive(Eq, @debug.Debug)
pub(all) struct CookieOptions {
  domain : String?
  expires : Int64?
  max_age : @Concurrent.Duration?
  path : String?
  priority : CookiePriority?
  http_only : Bool
  secure : Bool
  partitioned : Bool
  same_site : SameSite?
  host_only : Bool
}

///|
/// Cookie attributes; everything defaults to absent / false.
pub fn CookieOptions::new(
  domain? : String,
  expires? : Int64,
  max_age? : @Concurrent.Duration,
  path? : String,
  priority? : CookiePriority,
  http_only~ : Bool = false,
  secure~ : Bool = false,
  partitioned~ : Bool = false,
  same_site? : SameSite,
  host_only~ : Bool = false,
) -> CookieOptions {
  {
    domain,
    expires,
    max_age,
    path,
    priority,
    http_only,
    secure,
    partitioned,
    same_site,
    host_only,
  }
}

///|
/// A validated cookie. value_encoded is the percent-encoded wire form of value.
#derive(Eq, @debug.Debug)
pub struct Cookie {
  name : String
  value : String
  value_encoded : String
  options : CookieOptions?
}

///|
fn is_cookie_name_char(c : Char) -> Bool {
  let i = c.to_int()
  i > 0x20 && i < 0x7f && !"()<>@,;:\\\"/[]?={}".contains_char(c)
}

///|
fn is_cookie_value_char(c : Char) -> Bool {
  let i = c.to_int()
  i == 0x09 || (i >= 0x20 && i <= 0x7e) || (i >= 0x80 && i <= 0xff)
}

///|
fn validate_cookie_options(options : CookieOptions) -> Unit raise CookiesError {
  if options.domain is Some(domain) {
    // Effect's cookieDomainRegExp: /^[\t\x20-\x3a\x3c-\x7e\x80-\xff]+$/ (anything but
    // control characters and ';').
    let ok = domain != "" &&
      domain
      .iter()
      .all(c => {
        let i = c.to_int()
        i == 0x09 ||
        (i >= 0x20 && i <= 0x3a) ||
        (i >= 0x3c && i <= 0x7e) ||
        (i >= 0x80 && i <= 0xff)
      })
    if !ok {
      raise InvalidCookieDomain(domain)
    }
  }
  if options.path is Some(path) {
    let ok = path != "" &&
      path.iter().all(c => c.to_int() >= 0x20 && c.to_int() < 0x7f && c != ';')
    if !ok {
      raise InvalidCookiePath(path)
    }
  }
  if options.max_age is Some(max_age) && max_age.to_millis() is None {
    raise CookieInfinityMaxAge
  }
}

///|
fn validate_cookie(
  name : String,
  value_encoded : String,
  options : CookieOptions?,
) -> Unit raise CookiesError {
  if name == "" || !name.iter().all(is_cookie_name_char) {
    raise InvalidCookieName(name)
  }
  if value_encoded != "" && !value_encoded.iter().all(is_cookie_value_char) {
    raise InvalidCookieValue(value_encoded)
  }
  if options is Some(o) {
    validate_cookie_options(o)
  }
}

///|
/// Build a cookie, percent-encoding the value. Raises when the name, domain
/// or path contain characters that are not allowed, or max_age is infinite.
/// The checks are Effect's: the name is an RFC 9110 token, and the domain and path
/// may hold anything but control characters and `;` (so `"bad domain"` is accepted).
pub fn Cookie::make(
  name : String,
  value : String,
  options? : CookieOptions,
) -> Cookie raise CookiesError {
  let value_encoded = encode_uri_component(value)
  validate_cookie(name, value_encoded, options)
  { name, value, value_encoded, options, }
}

///|
/// Build a cookie, percent-encoding the value. Delegates to `Cookie::make`
/// (Effect `Cookies.makeCookie`).
pub fn Cookie::make_cookie(
  name : String,
  value : String,
  options? : CookieOptions,
) -> Cookie raise CookiesError {
  Cookie::make(name, value, options?)
}

///|
/// Build a cookie, percent-encoding the value, aborting on `CookiesError`
/// (Effect `Cookies.makeCookieUnsafe`).
pub fn Cookie::make_cookie_unsafe(
  name : String,
  value : String,
  options? : CookieOptions,
) -> Cookie {
  Cookie::make(name, value, options?) catch {
    err => abort("invalid cookie: \{@debug.to_string(err)}")
  }
}

///|
/// Set-Cookie header value of the cookie. Re-validates cookie name, value,
/// domain, path, and max_age before serializing to prevent attribute-delimiter
/// injection.
#alias(serialize_cookie)
pub fn Cookie::serialize(self : Cookie) -> String raise CookiesError {
  validate_cookie(self.name, self.value_encoded, self.options)
  let sb = StringBuilder()
  sb.write_string("\{self.name}=\{self.value_encoded}")
  guard self.options is Some(o) else { return sb.to_string() }
  if o.max_age is Some(max_age) && max_age.to_millis() is Some(ms) {
    sb.write_string("; Max-Age=\{ms / 1000L}")
  }
  if o.domain is Some(domain) && !o.host_only {
    sb.write_string("; Domain=\{domain}")
  }
  if o.path is Some(path) {
    sb.write_string("; Path=\{path}")
  }
  match o.priority {
    Some(Low) => sb.write_string("; Priority=Low")
    Some(Medium) => sb.write_string("; Priority=Medium")
    Some(High) => sb.write_string("; Priority=High")
    None => ()
  }
  if o.expires is Some(expires) {
    sb.write_string("; Expires=\{Headers::format_http_date(expires)}")
  }
  if o.http_only {
    sb.write_string("; HttpOnly")
  }
  if o.secure {
    sb.write_string("; Secure")
  }
  if o.partitioned {
    sb.write_string("; Partitioned")
  }
  match o.same_site {
    Some(Lax) => sb.write_string("; SameSite=Lax")
    Some(Strict) => sb.write_string("; SameSite=Strict")
    Some(NoRestriction) => sb.write_string("; SameSite=None")
    None => ()
  }
  sb.to_string()
}

///|
fn is_cookie_date_delimiter(c : Char) -> Bool {
  let i = c.to_int()
  i == 0x09 ||
  (i >= 0x20 && i <= 0x2f) ||
  (i >= 0x3b && i <= 0x40) ||
  (i >= 0x5b && i <= 0x60) ||
  (i >= 0x7b && i <= 0x7e)
}

///|
/// `min..max` leading ASCII digits of `s` followed by a non-digit or the end
/// (the RFC 6265 `1*2DIGIT ( non-digit *OCTET )` shape).
fn cookie_leading_digits(s : String, min : Int32, max : Int32) -> Int32? {
  let mut n = 0
  let mut count = 0
  for c in s {
    if !c.is_ascii_digit() {
      break
    }
    count = count + 1
    if count > max {
      return None
    }
    n = n * 10 + (c.to_int() - 48)
  }
  if count < min {
    None
  } else {
    Some(n)
  }
}

///|
fn cookie_time_token(token : String) -> (Int32, Int32, Int32)? {
  let parts = split_str(token, ":")
  if parts.length() != 3 {
    return None
  }
  let all_digits = (p : String) => p.iter().all(c => c.is_ascii_digit())
  if !all_digits(parts[0]) || !all_digits(parts[1]) {
    return None
  }
  match
    (
      cookie_leading_digits(parts[0], 1, 2),
      cookie_leading_digits(parts[1], 1, 2),
      cookie_leading_digits(parts[2], 1, 2),
    ) {
    (Some(h), Some(m), Some(s)) => Some((h, m, s))
    _ => None
  }
}

///|
/// Lenient cookie date parser (RFC 6265 5.1.1). Accepts the IMF-fixdate,
/// RFC 850, asctime and the common Netscape `Wed, 21-Oct-2015 07:28:00 GMT`
/// forms that real servers send in `Expires`.
fn cookie_date_to_millis(input : String) -> Int64? {
  let tokens : Array[String] = []
  let sb = StringBuilder()
  for c in input {
    if is_cookie_date_delimiter(c) {
      if sb.to_string() != "" {
        tokens.push(sb.to_string())
        sb.reset()
      }
    } else {
      sb.write_char(c)
    }
  }
  if sb.to_string() != "" {
    tokens.push(sb.to_string())
  }
  let mut time : (Int32, Int32, Int32)? = None
  let mut day : Int32? = None
  let mut month : Int32? = None
  let mut year : Int32? = None
  for token in tokens {
    if time is None && cookie_time_token(token) is Some(t) {
      time = Some(t)
      continue
    }
    if day is None && cookie_leading_digits(token, 1, 2) is Some(d) {
      day = Some(d)
      continue
    }
    if month is None && token.length() >= 3 {
      if month_index(sub(token, 0, 3)) is Some(m) {
        month = Some(m)
        continue
      }
    }
    if year is None && cookie_leading_digits(token, 2, 4) is Some(y) {
      year = Some(y)
    }
  }
  guard time is Some((h, mi, s)) &&
    day is Some(d) &&
    month is Some(mo) &&
    year is Some(y0) else {
    return None
  }
  let y = if y0 >= 70 && y0 <= 99 {
    y0 + 1900
  } else if y0 >= 0 && y0 <= 69 {
    y0 + 2000
  } else {
    y0
  }
  if d < 1 || d > 31 || y < 1601 || h > 23 || mi > 59 || s > 59 {
    return None
  }
  let days = days_from_civil(y, mo, d)
  if civil_from_days(days) != (y, mo, d) {
    return None
  }
  Some(days * 86400000L + ((h * 60 + mi) * 60 + s).to_int64() * 1000L)
}

///|
/// Parse one Set-Cookie header value. Unknown attributes are ignored;
/// returns None when there is no valid name=value pair. `Expires` is parsed
/// with the lenient RFC 6265 date algorithm (so the Netscape
/// `Wed, 21-Oct-2015 07:28:00 GMT` form is understood); unparsable dates are
/// ignored.
pub fn Cookie::parse_set_cookie(header : String) -> Cookie? {
  let parts = split_str(header, ";")
  guard parts.length() > 0 else { return None }
  guard parts[0].split_once("=") is Some((raw_name, raw_value)) else {
    return None
  }
  let name = trim_str(raw_name.to_owned())
  let value_encoded = trim_str(raw_value.to_owned())
  if name == "" || !name.iter().all(is_cookie_name_char) {
    return None
  }
  let mut domain : String? = None
  let mut expires : Int64? = None
  let mut max_age : @Concurrent.Duration? = None
  let mut path : String? = None
  let mut priority : CookiePriority? = None
  let mut http_only = false
  let mut secure = false
  let mut partitioned = false
  let mut same_site : SameSite? = None
  let mut has_option = false
  for i = 1; i < parts.length(); i = i + 1 {
    let (key, value) = match parts[i].split_once("=") {
      Some((k, v)) =>
        (trim_str(k.to_owned()).to_lower(), trim_str(v.to_owned()))
      None => (trim_str(parts[i]).to_lower(), "")
    }
    match key {
      "domain" => {
        // Effect keeps the domain's case (it is compared case-insensitively).
        let stripped = match value.strip_prefix(".") {
          Some(rest) => rest.to_owned()
          None => value
        }
        if stripped != "" {
          domain = Some(stripped)
          has_option = true
        }
      }
      "expires" =>
        if cookie_date_to_millis(value) is Some(ms) {
          expires = Some(ms)
          has_option = true
        }
      "max-age" => {
        let (negative, digits) = match value.strip_prefix("-") {
          Some(rest) => (true, rest.to_owned())
          None => (false, value)
        }
        if parse_digits(digits) is Some(seconds) {
          // Effect keeps a negative Max-Age as a negative duration.
          let d = @Concurrent.Duration::seconds(seconds)
          max_age = Some(if negative { d.negate() } else { d })
          has_option = true
        }
      }
      "path" =>
        if value.has_prefix("/") {
          path = Some(value)
          has_option = true
        }
      "priority" =>
        match value.to_lower() {
          "low" => {
            priority = Some(Low)
            has_option = true
          }
          "medium" => {
            priority = Some(Medium)
            has_option = true
          }
          "high" => {
            priority = Some(High)
            has_option = true
          }
          _ => ()
        }
      "httponly" => {
        http_only = true
        has_option = true
      }
      "secure" => {
        secure = true
        has_option = true
      }
      "partitioned" => {
        partitioned = true
        has_option = true
      }
      "samesite" =>
        match value.to_lower() {
          "lax" => {
            same_site = Some(Lax)
            has_option = true
          }
          "strict" => {
            same_site = Some(Strict)
            has_option = true
          }
          "none" => {
            same_site = Some(NoRestriction)
            has_option = true
          }
          _ => ()
        }
      _ => ()
    }
  }
  let options : CookieOptions? = if has_option {
    Some({
      domain,
      expires,
      max_age,
      path,
      priority,
      http_only,
      secure,
      partitioned,
      same_site,
      host_only: false,
    })
  } else {
    None
  }
  Some({
    name,
    value: percent_decode_or_self(value_encoded),
    value_encoded,
    options,
  })
}

///|
/// An immutable set of cookies keyed by name (Effect Cookies).
#derive(Eq, @debug.Debug)
pub struct Cookies {
  priv cookies : Array[Cookie]
}

///|
/// No cookies.
pub fn Cookies::empty() -> Cookies {
  { cookies: [], }
}

///|
/// Cookies from a list; a later cookie replaces an earlier one with the same
/// name, domain and path.
#alias(from_iterable)
pub fn Cookies::from_array(cookies : ArrayView[Cookie]) -> Cookies {
  let mut out = Cookies::empty()
  for c in cookies {
    out = out.set_cookie(c)
  }
  out
}

///|
/// Cookies from name/value pairs without attributes.
#alias(from_readonly_record)
pub fn Cookies::from_record(
  pairs : ArrayView[(String, String)],
) -> Cookies raise CookiesError {
  Cookies::empty().set_all(pairs)
}

///|
/// Parse Set-Cookie header values; invalid entries are skipped.
pub fn Cookies::from_set_cookie(headers : ArrayView[String]) -> Cookies {
  let mut out = Cookies::empty()
  for h in headers {
    if Cookie::parse_set_cookie(h) is Some(c) {
      out = out.set_cookie(c)
    }
  }
  out
}

///|
/// Whether there are no cookies.
pub fn Cookies::is_empty(self : Cookies) -> Bool {
  self.cookies.is_empty()
}

///|
/// Number of cookies.
pub fn Cookies::size(self : Cookies) -> Int32 {
  self.cookies.length()
}

///|
/// The cookies in insertion order.
pub fn Cookies::to_array(self : Cookies) -> Array[Cookie] {
  self.cookies.copy()
}

///|
/// The cookie set last under name (Effect `Cookies.get`; several cookies can
/// share a name when their domain or path differ).
pub fn Cookies::get(self : Cookies, name : String) -> Cookie? {
  for i = self.cookies.length() - 1; i >= 0; i = i - 1 {
    if self.cookies[i].name == name {
      return Some(self.cookies[i])
    }
  }
  None
}

///|
/// Effect's `cookieDomain`: the Domain attribute without one leading dot,
/// lower-cased; absent or empty is `None`.
fn cookie_identity_domain(cookie : Cookie) -> String? {
  guard cookie.options is Some({ domain: Some(d), .. }) else { return None }
  let d = if d.has_prefix(".") { d[1:].to_owned() } else { d }
  let lower = d.to_lower()
  if lower == "" {
    None
  } else {
    Some(lower)
  }
}

///|
fn cookie_identity_path(cookie : Cookie) -> String? {
  match cookie.options {
    Some(o) => o.path
    None => None
  }
}

///|
/// Decoded value of the cookie stored under name.
pub fn Cookies::get_value(self : Cookies, name : String) -> String? {
  match self.get(name) {
    Some(c) => Some(c.value)
    None => None
  }
}

///|
/// Add a cookie, replacing the one with the same name, domain and path (Effect
/// `Cookies.setCookie`). The domain is compared without a leading dot and
/// case-insensitively, a missing path only matches a missing path, and the new
/// cookie moves to the end (the order of `to_set_cookie_headers`).
pub fn Cookies::set_cookie(self : Cookies, cookie : Cookie) -> Cookies {
  let domain = cookie_identity_domain(cookie)
  let path = cookie_identity_path(cookie)
  let cookies = self.cookies.filter(existing => {
    !(existing.name == cookie.name &&
    cookie_identity_path(existing) == path &&
    cookie_identity_domain(existing) == domain)
  })
  cookies.push(cookie)
  { cookies, }
}

///|
/// Add several cookies, each replacing the one with the same name, domain and
/// path (see `set_cookie`).
pub fn Cookies::set_all_cookie(
  self : Cookies,
  cookies : ArrayView[Cookie],
) -> Cookies {
  let mut out = self
  for c in cookies {
    out = out.set_cookie(c)
  }
  out
}

///|
/// Build and add (or replace) a cookie; raises like Cookie::make.
pub fn Cookies::set(
  self : Cookies,
  name : String,
  value : String,
  options? : CookieOptions,
) -> Cookies raise CookiesError {
  self.set_cookie(Cookie::make(name, value, options?))
}

///|
/// Build and add several cookies sharing the same options.
pub fn Cookies::set_all(
  self : Cookies,
  pairs : ArrayView[(String, String)],
  options? : CookieOptions,
) -> Cookies raise CookiesError {
  let mut out = self
  for p in pairs {
    out = out.set(p.0, p.1, options?)
  }
  out
}

///|
/// Right-biased merge.
pub fn Cookies::merge(self : Cookies, other : Cookies) -> Cookies {
  self.set_all_cookie(other.cookies[:])
}

///|
/// Remove the cookie stored under name.
pub fn Cookies::remove(self : Cookies, name : String) -> Cookies {
  { cookies: self.cookies.filter(c => c.name != name), }
}

///|
/// Add a cookie that makes clients delete name: empty value, Max-Age=0 and an
/// Expires date in the past. Domain/path/security attributes of options are
/// kept so the deletion matches the original cookie.
pub fn Cookies::expire_cookie(
  self : Cookies,
  name : String,
  options? : CookieOptions,
) -> Cookies raise CookiesError {
  let base = match options {
    Some(o) => o
    None => CookieOptions::new()
  }
  self.set(name, "", options={
    ..base,
    max_age: Some(@Concurrent.Duration::zero()),
    expires: Some(0L),
  })
}

///|
/// Cookie request header value ("a=1; b=2"): one entry per name, in the order
/// names first appear, with the value of the cookie set last (Effect
/// `Cookies.toCookieHeader`).
pub fn Cookies::to_cookie_header(self : Cookies) -> String {
  let latest : Map[String, String] = Map([])
  for c in self.cookies {
    latest[c.name] = c.value_encoded
  }
  latest.iter().map(kv => "\{kv.0}=\{kv.1}").collect().join("; ")
}

///|
/// Name to decoded value (the cookie set last wins).
pub fn Cookies::to_record(self : Cookies) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for c in self.cookies {
    out[c.name] = c.value
  }
  out
}

///|
/// One Set-Cookie header value per cookie. Raises `CookiesError` if any
/// cookie fails attribute/name/value validation.
pub fn Cookies::to_set_cookie_headers(
  self : Cookies,
) -> Array[String] raise CookiesError {
  let out : Array[String] = []
  for c in self.cookies {
    out.push(c.serialize())
  }
  out
}

///|
/// Parse a Cookie request header into name to value. The first occurrence of
/// a name wins, quoted values are unquoted only when both leading and trailing
/// quotes match, and percent-escapes are decoded when well formed.
pub fn Cookies::parse_header(header : String) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for part in split_str(header, ";") {
    guard part.split_once("=") is Some((k, v)) else { continue }
    let key = trim_str(k.to_owned())
    if out.contains(key) {
      continue
    }
    let mut value = trim_str(v.to_owned())
    if value.has_prefix("\"") && value.has_suffix("\"") && value.length() >= 2 {
      value = trim_str(sub(value, 1, value.length() - 1))
    }
    out[key] = percent_decode_or_self(value)
  }
  out
}

///|
fn cookie_default_path(pathname : String) -> String {
  if !pathname.has_prefix("/") {
    return "/"
  }
  let chars = pathname.to_array()
  let mut last_slash = -1
  for i = 0; i < chars.length(); i = i + 1 {
    if chars[i] == '/' {
      last_slash = i
    }
  }
  if last_slash <= 0 {
    "/"
  } else {
    slice_chars(chars, 0, last_slash)
  }
}

///|
/// Merge cookies set by `url` into an array of client cookies, returning a new
/// array (Effect Cookies.mergeIntoArray). Handles RFC 6265 host-only scoping,
/// domain matching, default path derivation, Max-Age/Expires expiry resolution,
/// in-place replacement by `(name, domain, path)`, and removal of expired cookies.
pub fn Cookies::merge_into_array(
  existing : ArrayView[Cookie],
  url : String,
  cookies : Cookies,
  now_ms : Int64,
) -> Array[Cookie] {
  let parsed = Url::from_string(url) catch { _ => return existing.to_owned() }
  let host = parsed.hostname.to_lower()
  if host == "" {
    return existing.to_owned()
  }
  let default_path = cookie_default_path(parsed.pathname)
  let out = existing.to_owned()
  for incoming in cookies.cookies {
    let base_opts = match incoming.options {
      Some(o) => o
      None => CookieOptions::new()
    }
    let (domain, host_only) = match base_opts.domain {
      None => (Some(host), true)
      Some(raw_domain) => {
        let d = match raw_domain.strip_prefix(".") {
          Some(rest) => rest.to_owned().to_lower()
          None => raw_domain.to_lower()
        }
        // Effect ~scopeCookie~: a ~Domain~ attribute is rejected for IP hosts
        // and when it does not domain-match; a single-label attribute is only
        // kept (host-only) when it equals the host.
        if d == "" {
          (Some(host), true)
        } else {
          if cookie_request_is_ip(host) ||
            !cookie_request_domain_matches(host, d) {
            continue
          }
          if d.contains(".") {
            (Some(d), false)
          } else if d == host {
            (Some(host), true)
          } else {
            continue
          }
        }
      }
    }
    let path = match base_opts.path {
      Some(p) if p.has_prefix("/") => Some(p)
      _ => Some(default_path)
    }
    let expires : Int64? = match base_opts.max_age {
      Some(d) =>
        match d.to_millis() {
          Some(ms) => Some(now_ms + ms)
          None => None
        }
      None => base_opts.expires
    }
    let expired = match expires {
      Some(exp) => exp <= now_ms
      None => false
    }
    let normalized : Cookie = {
      ..incoming,
      options: Some({
        ..base_opts,
        domain,
        path,
        expires,
        max_age: None,
        host_only,
      }),
    }
    let mut found_idx = -1
    for i = 0; i < out.length(); i = i + 1 {
      let cur = out[i]
      let cur_domain = match cur.options {
        Some(o) => o.domain
        None => None
      }
      let cur_path = match cur.options {
        Some(o) => o.path
        None => None
      }
      if cur.name == normalized.name && cur_domain == domain && cur_path == path {
        found_idx = i
        break
      }
    }
    if expired {
      if found_idx >= 0 {
        ignore(out.remove(found_idx))
      }
    } else if found_idx >= 0 {
      out[found_idx] = normalized
    } else {
      out.push(normalized)
    }
  }
  out
}

///|
/// Effect ~cookieDomain~: the ~Domain~ attribute without a leading dot, lower
/// cased, or ~None~ when absent or empty.
fn cookie_domain_key(c : Cookie) -> String? {
  match c.options {
    Some({ domain: Some(d), .. }) => {
      let stripped = match d.strip_prefix(".") {
        Some(rest) => rest.to_owned()
        None => d
      }
      let stripped = stripped.to_lower()
      if stripped == "" {
        None
      } else {
        Some(stripped)
      }
    }
    _ => None
  }
}

///|
/// Effect ~cookiePath~: the ~Path~ attribute when it starts with ~"/"~, else ~"/"~.
fn cookie_path_key(c : Cookie) -> String {
  match c.options {
    Some({ path: Some(p), .. }) if p.has_prefix("/") => p
    _ => "/"
  }
}

///|
fn cookie_request_is_ip(host : String) -> Bool {
  if host.has_prefix("[") {
    return true
  }
  let parts = split_str(host, ".")
  if parts.length() != 4 {
    return false
  }
  for p in parts {
    if p == "" || !p.iter().all(ch => ch >= '0' && ch <= '9') {
      return false
    }
    match parse_digits(p) {
      Some(n) if n >= 0L && n <= 255L => ()
      _ => return false
    }
  }
  true
}

///|
fn cookie_request_domain_matches(host : String, domain : String) -> Bool {
  host == domain ||
  (host.has_suffix(".\{domain}") && !cookie_request_is_ip(host))
}

///|
fn cookie_request_path_matches(request_path : String, path : String) -> Bool {
  if request_path == path {
    return true
  }
  if !request_path.has_prefix(path) {
    return false
  }
  if path.has_suffix("/") {
    return true
  }
  let rc = request_path.to_array()
  let n = path.to_array().length()
  n < rc.length() && rc[n] == '/'
}

///|
/// Serializes the client cookies (as stored by ~Cookies::merge_into_array~) to
/// send with a request to ~url~ into a ~Cookie~ header value, keeping only the
/// cookies whose domain, path, expiry and ~Secure~ flag allow it, longest path
/// first (Effect ~Cookies.toRequestCookieHeader~). ~None~ when ~url~ does not
/// parse or no cookie matches.
pub fn Cookies::to_request_cookie_header(
  self : ArrayView[Cookie],
  url : String,
  now_ms : Int64,
) -> String? {
  let parsed = Url::from_string(url) catch { _ => return None }
  let host = parsed.hostname
  let secure = parsed.protocol == "https:"
  let matching : Array[Cookie] = []
  for cookie in self {
    let domain = cookie_domain_key(cookie)
    let o = cookie.options
    let host_only = match o {
      Some(x) => x.host_only
      None => false
    }
    let domain_ok = match domain {
      Some(d) =>
        if host_only {
          host == d
        } else {
          cookie_request_domain_matches(host, d)
        }
      None => false
    }
    if !domain_ok {
      continue
    }
    if !cookie_request_path_matches(parsed.pathname, cookie_path_key(cookie)) {
      continue
    }
    let expired = match o {
      Some({ expires: Some(e), .. }) => !(e > now_ms)
      _ => false
    }
    if expired {
      continue
    }
    let is_secure = match o {
      Some(x) => x.secure
      None => false
    }
    if !secure && is_secure {
      continue
    }
    matching.push(cookie)
  }
  if matching.is_empty() {
    return None
  }
  matching.sort_by((a, b) => {
    cookie_path_key(b).length().compare(cookie_path_key(a).length())
  })
  Some(matching.map(c => "\{c.name}=\{c.value_encoded}").join("; "))
}
