/// - **Overlay**: higher-order — Effect-v4 `Config` sequencing (`flat_map`/`all`) and schema-free primitives.

///|
/// Sequence a config that depends on the value of this one (Effect `Config.flatMap`):
/// load `self`, then load the config returned by `f` against the same provider and path.
pub fn[A, B] Config::flat_map(
  self : Config[A],
  f : (A) -> Config[B],
) -> Config[B] {
  {
    run: (provider, path) => {
      match (self.run)(provider, path) {
        Ok((a, _)) => (f(a).run)(provider, path)
        Err(e) => Err(e)
      }
    },
  }
}

///|
/// Recursive wrapper describing either a single `Config[A]` leaf or a nested map
/// of named `ConfigWrap[A]` entries (Effect `Config.Wrap`), converted to a single
/// `Config` via `Config::unwrap`.
pub(all) enum ConfigWrap[A] {
  Single(Config[A])
  Group(Map[String, ConfigWrap[A]])
}

///|
/// Unwrapped structured configuration value produced by `Config::unwrap`.
#derive(Eq, @debug.Debug)
pub(all) enum ConfigTree[A] {
  Leaf(A)
  Branch(Map[String, ConfigTree[A]])
}

///|
/// Return the leaf value if this `ConfigTree` is a `Leaf`, otherwise `None`.
pub fn[A] ConfigTree::as_leaf(self : ConfigTree[A]) -> A? {
  match self {
    Leaf(v) => Some(v)
    Branch(_) => None
  }
}

///|
/// Look up a named child inside a `Branch` node, returning `None` for leaves or missing keys.
pub fn[A] ConfigTree::get(self : ConfigTree[A], key : String) -> ConfigTree[A]? {
  match self {
    Branch(entries) => entries.get(key)
    Leaf(_) => None
  }
}

///|
/// Unwrap a nested `ConfigWrap[A]` descriptor into a single `Config[ConfigTree[A]]`
/// (Effect `Config.unwrap`). Every leaf `Config` is evaluated against the current
/// provider and path, and multiple failures are accumulated with `ConfigError::And`.
pub fn[A] Config::unwrap(wrapped : ConfigWrap[A]) -> Config[ConfigTree[A]] {
  match wrapped {
    Single(cfg) => cfg.map(v => ConfigTree::Leaf(v))
    Group(entries) => {
      let pairs : Array[(String, Config[ConfigTree[A]])] = []
      for k, child in entries {
        pairs.push((k, Config::unwrap(child)))
      }
      {
        run: (provider, path) => {
          let out : Map[String, ConfigTree[A]] = Map([])
          let mut error : ConfigError? = None
          for pair in pairs {
            let (k, cfg) = pair
            match (cfg.run)(provider, path) {
              Ok((v, _)) => out[k] = v
              Err(e) =>
                error = match error {
                  None => Some(e)
                  Some(prev) => Some(And(prev, e))
                }
            }
          }
          match error {
            None => Ok((Branch(out), cfg_copy_path(path)))
            Some(e) => Err(e)
          }
        },
      }
    }
  }
}

///|
/// Combine a homogeneous collection of configs into one config of an array (Effect
/// `Config.all` over an iterable). Every config is evaluated and all failures are
/// accumulated with `ConfigError::And`. Use `zip`/`zip3`/`zip4` for heterogeneous tuples.
pub fn[A] Config::all(configs : ArrayView[Config[A]]) -> Config[Array[A]] {
  let owned : Array[Config[A]] = []
  for c in configs {
    owned.push(c)
  }
  {
    run: (provider, path) => {
      let out : Array[A] = []
      let mut error : ConfigError? = None
      for c in owned {
        match (c.run)(provider, path) {
          Ok((v, _)) => out.push(v)
          Err(e) =>
            error = match error {
              None => Some(e)
              Some(prev) => Some(And(prev, e))
            }
        }
      }
      match error {
        None => Ok((out, cfg_copy_path(path)))
        Some(e) => Err(e)
      }
    },
  }
}

///|
fn[A] cfg_parsed(
  name : String,
  parse : (String) -> Result[A, String],
) -> Config[A] {
  {
    run: (provider, path) => {
      match cfg_read_named_leaf(provider, path, name) {
        Err(e) => Err(e)
        Ok((raw, full)) =>
          match parse(raw) {
            Ok(v) => Ok((v, full))
            Err(msg) => Err(InvalidData(full, msg))
          }
      }
    },
  }
}

///|
/// Read a required string at `name` that must not be empty (Effect `Config.NonEmptyString`).
pub fn Config::non_empty_string(name : String) -> Config[String] {
  cfg_parsed(name, raw => {
    if raw.is_empty() {
      Err("expected a non-empty string")
    } else {
      Ok(raw)
    }
  })
}

///|
/// Read a required finite floating-point number at `name`, rejecting `NaN` and
/// `±Infinity` (Effect `Config.Finite`; `Config::double` is the counterpart of `Config.Number`).
pub fn Config::finite(name : String) -> Config[Double] {
  cfg_parsed(name, raw => {
    match cfg_parse_double(raw) {
      Some(v) if !v.is_nan() && !v.is_inf() => Ok(v)
      _ => Err("invalid finite number '\{raw}'")
    }
  })
}

///|
/// Read a network port at `name`: an integer between 1 and 65535 inclusive (Effect `Config.Port`).
pub fn Config::port(name : String) -> Config[Int32] {
  cfg_parsed(name, raw => {
    match cfg_parse_int32(raw) {
      Some(v) if v >= 1 && v <= 65535 => Ok(v)
      _ => Err("invalid port '\{raw}': expected an integer between 1 and 65535")
    }
  })
}

///|
/// Read a log-level name at `name` (Effect `Config.LogLevel`). Accepted values are exactly
/// `All`, `Fatal`, `Error`, `Warn`, `Info`, `Debug`, `Trace` and `None`; the validated name is
/// returned as a string because the logger's level type lives in an async package.
pub fn Config::log_level(name : String) -> Config[String] {
  cfg_parsed(name, raw => {
    match raw {
      "All"
      | "Fatal"
      | "Error"
      | "Warn"
      | "Info"
      | "Debug"
      | "Trace"
      | "None" => Ok(raw)
      _ =>
        Err(
          "invalid log level '\{raw}': expected one of All, Fatal, Error, Warn, Info, Debug, Trace, None",
        )
    }
  })
}

///|
fn cfg_is_url(raw0 : String) -> Bool {
  // WHATWG URL parsing strips leading and trailing C0 controls and spaces.
  let raw = raw0
    .trim(
      chars=" \u0000\u0001\u0002\u0003\u0004\u0005\u0006\u0007\u0008\u0009\u000A\u000B\u000C\u000D\u000E\u000F\u0010\u0011\u0012\u0013\u0014\u0015\u0016\u0017\u0018\u0019\u001A\u001B\u001C\u001D\u001E\u001F",
    )
    .to_owned()
  let chars = cfg_chars(raw)
  let n = chars.length()
  if n == 0 {
    return false
  }
  let is_alpha = (c : Char) => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
  if !is_alpha(chars[0]) {
    return false
  }
  let mut i = 1
  while i < n &&
        (
          is_alpha(chars[i]) ||
          (chars[i] >= '0' && chars[i] <= '9') ||
          chars[i] == '+' ||
          chars[i] == '.' ||
          chars[i] == '-'
        ) {
    i += 1
  }
  // An empty remainder ("a:") is a valid URL, except for the special schemes
  // that need a host ("http:", "https:", "ws:", "wss:", "ftp:").
  if i >= n || chars[i] != ':' {
    return false
  }
  if i + 1 == n {
    let scheme = cfg_to_lower(cfg_chars_to_string(chars[0:i]))
    if scheme == "http" ||
      scheme == "https" ||
      scheme == "ws" ||
      scheme == "wss" ||
      scheme == "ftp" {
      return false
    }
  }
  for j in (i + 1)..<n {
    if cfg_is_space(chars[j]) {
      return false
    }
  }
  // hierarchical URLs need a non-empty authority or path after "//"
  if i + 2 < n && chars[i + 1] == '/' && chars[i + 2] == '/' {
    return i + 3 < n || cfg_to_lower(cfg_chars_to_string(chars[0:i])) == "file"
  }
  true
}

///|
/// Read an absolute URL at `name` (Effect `Config.URL`). The value must have the shape
/// `scheme:rest` with an RFC 3986 scheme, no whitespace, and a non-empty remainder; the
/// validated text is returned unchanged since core has no URL type.
pub fn Config::url(name : String) -> Config[String] {
  cfg_parsed(name, raw => {
    if cfg_is_url(raw) {
      Ok(raw)
    } else {
      Err("invalid URL '\{raw}'")
    }
  })
}

///|
fn cfg_digits(chars : Array[Char], from : Int32, count : Int32) -> Int32? {
  if from + count > chars.length() {
    return None
  }
  let mut acc = 0
  for i in from..<(from + count) {
    let c = chars[i]
    if c < '0' || c > '9' {
      return None
    }
    acc = acc * 10 + (c.to_int() - '0'.to_int())
  }
  Some(acc)
}

///|
fn cfg_days_from_civil(year : Int32, month : Int32, day : Int32) -> Int64 {
  let y = if month <= 2 { year - 1 } else { year }
  let era = (if y >= 0 { y } else { y - 399 }) / 400
  let yoe = y - era * 400
  let mp = (month + 9) % 12
  let doy = (153 * mp + 2) / 5 + day - 1
  let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
  era.to_int64() * 146097L + doe.to_int64() - 719468L
}

///|
fn cfg_parse_iso_date(raw : String) -> Int64? {
  let chars = cfg_chars(cfg_trim(raw))
  let n = chars.length()
  guard cfg_digits(chars, 0, 4) is Some(year) else { return None }
  guard n >= 10 && chars[4] == '-' && chars[7] == '-' else { return None }
  guard cfg_digits(chars, 5, 2) is Some(month) else { return None }
  guard cfg_digits(chars, 8, 2) is Some(day) else { return None }
  guard month >= 1 && month <= 12 && day >= 1 else { return None }
  // JavaScript's Date rolls an out-of-range day into the next month
  // ("2023-02-29" is March 1), but rejects days above 31.
  guard day <= 31 else { return None }
  let mut ms = cfg_days_from_civil(year, month, day) * 86_400_000L
  if n == 10 {
    return Some(ms)
  }
  guard chars[10] == 'T' || chars[10] == 't' || chars[10] == ' ' else {
    return None
  }
  guard cfg_digits(chars, 11, 2) is Some(hour) else { return None }
  guard n >= 16 && chars[13] == ':' else { return None }
  guard cfg_digits(chars, 14, 2) is Some(minute) else { return None }
  guard hour <= 23 && minute <= 59 else { return None }
  ms += hour.to_int64() * 3_600_000L + minute.to_int64() * 60_000L
  let mut i = 16
  if i < n && chars[i] == ':' {
    guard cfg_digits(chars, i + 1, 2) is Some(second) else { return None }
    guard second <= 59 else { return None }
    ms += second.to_int64() * 1000L
    i += 3
    if i < n && (chars[i] == '.' || chars[i] == ',') {
      i += 1
      let start = i
      let mut frac = 0L
      let mut scale = 100L
      while i < n && chars[i] >= '0' && chars[i] <= '9' {
        frac += (chars[i].to_int() - '0'.to_int()).to_int64() * scale
        scale = scale / 10L
        i += 1
      }
      guard i > start else { return None }
      ms += frac
    }
  }
  if i == n {
    return Some(ms)
  }
  if (chars[i] == 'Z' || chars[i] == 'z') && i + 1 == n {
    return Some(ms)
  }
  guard chars[i] == '+' || chars[i] == '-' else { return None }
  let sign = if chars[i] == '+' { 1L } else { -1L }
  guard cfg_digits(chars, i + 1, 2) is Some(off_h) else { return None }
  let mut j = i + 3
  if j < n && chars[j] == ':' {
    j += 1
  }
  // JavaScript requires the offset minutes ("+08" is invalid, "+0800" is not).
  let off_m = if j == n {
    return None
  } else {
    guard cfg_digits(chars, j, 2) is Some(m) && j + 2 == n else { return None }
    m
  }
  guard off_h <= 23 && off_m <= 59 else { return None }
  Some(ms - sign * (off_h.to_int64() * 3_600_000L + off_m.to_int64() * 60_000L))
}

///|
/// Read an ISO-8601 date or date-time at `name` and return it as milliseconds since the
/// Unix epoch (Effect `Config.Date`). Accepted forms: `YYYY-MM-DD`, optionally followed by
/// `THH:MM`, `:SS`, a fraction, and `Z` or a `±HH:MM` offset. A date-time without an offset
/// is interpreted as UTC (JavaScript would use the local zone, which is unavailable here).
pub fn Config::date(name : String) -> Config[Int64] {
  cfg_parsed(name, raw => {
    match cfg_parse_iso_date(raw) {
      Some(ms) => Ok(ms)
      None => Err("invalid ISO-8601 date '\{raw}'")
    }
  })
}

///|
/// Construct a `ConfigProvider` over a JSON value like `from_json`, but with Effect's
/// `ConfigProvider.fromUnknown` treatment of empty strings: an empty string value counts
/// as missing unless `preserve_empty_strings` is `true`.
pub fn ConfigProvider::from_unknown(
  root : @json.Json,
  preserve_empty_strings~ : Bool = false,
) -> ConfigProvider {
  let base = ConfigProvider::from_json(root)
  if preserve_empty_strings {
    return base
  }
  cfg_make_provider(
    path => {
      match (base.lookup_fn)(path) {
        Ok(Some("")) => Ok(None)
        other => other
      }
    },
    base.list_len_fn,
    base.map_fn,
    base.keys_fn,
  )
}

///|
/// Scope all lookups on this provider under one leading `prefix` segment (Effect
/// `ConfigProvider.nested` with a string prefix); see `within` for a multi-segment prefix.
pub fn ConfigProvider::nested(
  self : ConfigProvider,
  prefix : String,
) -> ConfigProvider {
  self.within([prefix][:])
}
