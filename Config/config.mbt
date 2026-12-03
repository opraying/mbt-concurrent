/// - **Overlay**: higher-order — Composable Effect-v4 `Config[A]`, `ConfigProvider`, and accumulating `ConfigError`.

///|
/// Structured configuration error preserving full key paths and accumulated `And`/`Or` failures.
#derive(Eq, @debug.Debug)
pub(all) enum ConfigError {
  Missing(Array[String], String)
  InvalidData(Array[String], String)
  SourceUnavailable(String)
  And(ConfigError, ConfigError)
  Or(ConfigError, ConfigError)
}

///|
pub impl Show for ConfigError with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend ConfigError with Show::{output}

///|
fn cfg_format_path(path : ArrayView[String]) -> String {
  if path.is_empty() {
    return "<root>"
  }
  let sb = StringBuilder()
  for i in 0..<path.length() {
    if i > 0 {
      sb.write_string(".")
    }
    sb.write_string(path[i])
  }
  sb.to_string()
}

///|
/// Render this `ConfigError` as a human-readable multi-line diagnostic string.
pub fn ConfigError::pretty(self : ConfigError) -> String {
  match self {
    Missing(path, msg) => "Missing(\{cfg_format_path(path[:])}): \{msg}"
    InvalidData(path, msg) => "InvalidData(\{cfg_format_path(path[:])}): \{msg}"
    SourceUnavailable(msg) => "SourceUnavailable: \{msg}"
    And(left, right) => "\{left.pretty()}\n\{right.pretty()}"
    Or(left, right) => "(\{left.pretty()}) OR (\{right.pretty()})"
  }
}

///|
fn cfg_is_missing_only(err : ConfigError) -> Bool {
  match err {
    Missing(_, _) => true
    And(l, r) => cfg_is_missing_only(l) && cfg_is_missing_only(r)
    // An Or keeps both attempts for diagnostics; the outcome is the
    // fallback's, so it is absent exactly when the fallback is.
    Or(_, r) => cfg_is_missing_only(r)
    InvalidData(_, _) | SourceUnavailable(_) => false
  }
}

///|
/// Configuration source capable of resolving nested keys, arrays, and maps.
pub struct ConfigProvider {
  priv lookup_fn : (ArrayView[String]) -> Result[String?, ConfigError]
  priv list_len_fn : (ArrayView[String]) -> Result[Int32?, ConfigError]
  priv map_fn : (ArrayView[String]) -> Result[Map[String, String]?, ConfigError]
  priv keys_fn : (ArrayView[String]) -> Result[Array[String]?, ConfigError]
  priv map_input_fn : ((Array[String]) -> Array[String]) -> ConfigProvider
}

///|
fn cfg_make_source(
  lookup_fn : (ArrayView[String]) -> Result[String?, ConfigError],
  list_len_fn : (ArrayView[String]) -> Result[Int32?, ConfigError],
  map_fn : (ArrayView[String]) -> Result[Map[String, String]?, ConfigError],
  keys_fn : (ArrayView[String]) -> Result[Array[String]?, ConfigError],
  transform : (Array[String]) -> Array[String],
) -> ConfigProvider {
  {
    lookup_fn: path => lookup_fn(transform(cfg_copy_path(path))[:]),
    list_len_fn: path => list_len_fn(transform(cfg_copy_path(path))[:]),
    map_fn: path => map_fn(transform(cfg_copy_path(path))[:]),
    keys_fn: path => keys_fn(transform(cfg_copy_path(path))[:]),
    map_input_fn: f => {
      cfg_make_source(lookup_fn, list_len_fn, map_fn, keys_fn, path => {
        f(transform(path))
      })
    },
  }
}

///|
fn cfg_make_provider(
  lookup_fn : (ArrayView[String]) -> Result[String?, ConfigError],
  list_len_fn : (ArrayView[String]) -> Result[Int32?, ConfigError],
  map_fn : (ArrayView[String]) -> Result[Map[String, String]?, ConfigError],
  keys_fn : (ArrayView[String]) -> Result[Array[String]?, ConfigError],
) -> ConfigProvider {
  cfg_make_source(lookup_fn, list_len_fn, map_fn, keys_fn, path => path)
}

///|
fn cfg_join_path(path : ArrayView[String], delim : String) -> String {
  let sb = StringBuilder()
  for i in 0..<path.length() {
    if i > 0 {
      sb.write_string(delim)
    }
    sb.write_string(path[i])
  }
  sb.to_string()
}

///|
fn cfg_copy_path(path : ArrayView[String]) -> Array[String] {
  let out : Array[String] = Array(capacity=path.length())
  for s in path {
    out.push(s)
  }
  out
}

///|
fn cfg_push_path(path : ArrayView[String], segment : String) -> Array[String] {
  let out : Array[String] = Array(capacity=path.length() + 1)
  for s in path {
    out.push(s)
  }
  out.push(segment)
  out
}

///|
fn cfg_append_path(path : ArrayView[String], segment : String) -> Array[String] {
  if segment.is_empty() {
    return cfg_copy_path(path)
  }
  cfg_push_path(path, segment)
}

///|
fn cfg_is_ws(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

///|
fn cfg_trim(s : String) -> String {
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  let mut start = 0
  let mut end = chars.length()
  while start < end && cfg_is_ws(chars[start]) {
    start += 1
  }
  while end > start && cfg_is_ws(chars[end - 1]) {
    end -= 1
  }
  let sb = StringBuilder()
  let mut i = start
  while i < end {
    sb.write_char(chars[i])
    i += 1
  }
  sb.to_string()
}

///|
fn cfg_to_lower(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    if c >= 'A' && c <= 'Z' {
      sb.write_char(Int32::unsafe_to_char(c.to_int() + 32))
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn cfg_to_upper(s : String) -> String {
  let sb = StringBuilder()
  for c in s {
    if c >= 'a' && c <= 'z' {
      sb.write_char(Int32::unsafe_to_char(c.to_int() - 32))
    } else {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
fn cfg_split_words(segment : String) -> Array[String] {
  let chars : Array[Char] = []
  for c in segment {
    chars.push(c)
  }
  let words : Array[String] = []
  let buf = StringBuilder()
  let mut has_chars = false
  let n = chars.length()
  for i in 0..<n {
    let c = chars[i]
    if c == '_' || c == '-' || c == ' ' || c == '.' {
      if has_chars {
        words.push(buf.to_string())
        buf.reset()
        has_chars = false
      }
    } else {
      let is_upper = c >= 'A' && c <= 'Z'
      let prev_lower_or_digit = if i > 0 {
        let p = chars[i - 1]
        (p >= 'a' && p <= 'z') || (p >= '0' && p <= '9')
      } else {
        false
      }
      let next_lower = if i + 1 < n {
        let nx = chars[i + 1]
        nx >= 'a' && nx <= 'z'
      } else {
        false
      }
      let prev_upper = if i > 0 {
        let p = chars[i - 1]
        p >= 'A' && p <= 'Z'
      } else {
        false
      }
      if is_upper &&
        has_chars &&
        (prev_lower_or_digit || (prev_upper && next_lower)) {
        words.push(buf.to_string())
        buf.reset()
      }
      buf.write_char(c)
      has_chars = true
    }
  }
  if has_chars {
    words.push(buf.to_string())
  }
  words
}

///|
fn cfg_segment_constant_case(segment : String) -> String {
  let words = cfg_split_words(segment)
  let sb = StringBuilder()
  for i in 0..<words.length() {
    if i > 0 {
      sb.write_char('_')
    }
    sb.write_string(cfg_to_upper(words[i]))
  }
  sb.to_string()
}

///|
fn cfg_segment_kebab_case(segment : String) -> String {
  let words = cfg_split_words(segment)
  let sb = StringBuilder()
  for i in 0..<words.length() {
    if i > 0 {
      sb.write_char('-')
    }
    sb.write_string(cfg_to_lower(words[i]))
  }
  sb.to_string()
}

///|
fn cfg_starts_with_and_strip(s : String, prefix : String) -> String? {
  if prefix.is_empty() {
    return Some(s)
  }
  let sc : Array[Char] = []
  for c in s {
    sc.push(c)
  }
  let pc : Array[Char] = []
  for c in prefix {
    pc.push(c)
  }
  if sc.length() < pc.length() {
    return None
  }
  for i in 0..<pc.length() {
    if sc[i] != pc[i] {
      return None
    }
  }
  let sb = StringBuilder()
  let mut i = pc.length()
  while i < sc.length() {
    sb.write_char(sc[i])
    i += 1
  }
  Some(sb.to_string())
}

///|
fn cfg_split_delim(input : String, delim : String) -> Array[String] {
  if delim.is_empty() {
    return [input]
  }
  let sc : Array[Char] = []
  for c in input {
    sc.push(c)
  }
  let dc : Array[Char] = []
  for c in delim {
    dc.push(c)
  }
  let dlen = dc.length()
  let slen = sc.length()
  let out : Array[String] = []
  let cur = StringBuilder()
  let mut i = 0
  while i < slen {
    let mut matched = false
    if i + dlen <= slen {
      matched = true
      for j in 0..<dlen {
        if sc[i + j] != dc[j] {
          matched = false
          break
        }
      }
    }
    if matched {
      out.push(cur.to_string())
      cur.reset()
      i += dlen
    } else {
      cur.write_char(sc[i])
      i += 1
    }
  }
  out.push(cur.to_string())
  out
}

///|
/// Construct a `ConfigProvider` backed by a flat string map joined by `path_delim` (defaults to `"."`).
pub fn ConfigProvider::from_map(
  entries : Map[String, String],
  path_delim~ : String = ".",
) -> ConfigProvider {
  let snapshot : Map[String, String] = Map([])
  entries.each((k, v) => snapshot[k] = v)
  let lookup_fn = (path : ArrayView[String]) => {
    let key = cfg_join_path(path, path_delim)
    Ok(snapshot.get(key))
  }
  let list_len_fn = (_path : ArrayView[String]) => Ok(None)
  let map_fn = (path : ArrayView[String]) => {
    let base = cfg_join_path(path, path_delim)
    let prefix = if base.is_empty() { "" } else { "\{base}\{path_delim}" }
    let out : Map[String, String] = Map([])
    let mut found = false
    snapshot.each((k, v) => {
      match cfg_starts_with_and_strip(k, prefix) {
        Some(rest) if !rest.is_empty() => {
          out[rest] = v
          found = true
        }
        _ => ()
      }
    })
    if found {
      Ok(Some(out))
    } else {
      Ok(None)
    }
  }
  let keys_fn = (path : ArrayView[String]) => {
    let base = cfg_join_path(path, path_delim)
    let prefix = if base.is_empty() { "" } else { "\{base}\{path_delim}" }
    let seen : Map[String, Bool] = Map([])
    let out : Array[String] = []
    snapshot.each((k, _v) => {
      match cfg_starts_with_and_strip(k, prefix) {
        Some(rest) if !rest.is_empty() => {
          let parts = cfg_split_delim(rest, path_delim)
          let first = parts[0]
          if !seen.contains(first) {
            seen[first] = true
            out.push(first)
          }
        }
        _ => ()
      }
    })
    if out.is_empty() {
      Ok(None)
    } else {
      Ok(Some(out))
    }
  }
  cfg_make_provider(lookup_fn, list_len_fn, map_fn, keys_fn)
}

///|
/// Construct a `ConfigProvider` from `(key, value)` entries joined by `path_delim` (defaults to `"."`).
pub fn ConfigProvider::from_entries(
  entries : ArrayView[(String, String)],
  path_delim~ : String = ".",
) -> ConfigProvider {
  let m : Map[String, String] = Map([])
  for pair in entries {
    m[pair.0] = pair.1
  }
  ConfigProvider::from_map(m, path_delim~)
}

///|
fn cfg_parse_nonneg_index(s : String) -> Int32? {
  if s.is_empty() {
    return None
  }
  let mut acc = 0
  for c in s {
    if c < '0' || c > '9' {
      return None
    }
    let d = c.to_int() - '0'.to_int()
    if acc > 200_000_000 {
      return None
    }
    acc = acc * 10 + d
  }
  Some(acc)
}

///|
fn cfg_resolve_json(root : @json.Json, path : ArrayView[String]) -> @json.Json? {
  let mut cur = root
  for seg in path {
    match cur {
      Object(obj) =>
        match obj.get(seg) {
          Some(next) => cur = next
          None => return None
        }
      Array(arr) =>
        match cfg_parse_nonneg_index(seg) {
          Some(idx) if idx >= 0 && idx < arr.length() => cur = arr[idx]
          _ => return None
        }
      _ => return None
    }
  }
  Some(cur)
}

///|
fn cfg_json_scalar_string(value : @json.Json) -> String? {
  match value {
    String(s) => Some(s)
    True => Some("true")
    False => Some("false")
    Number(n, repr~) =>
      match repr {
        Some(r) => Some(r)
        None => {
          let i = n.to_int64()
          if i.to_double() == n {
            Some(i.to_string())
          } else {
            Some(n.to_string())
          }
        }
      }
    Null | Array(_) | Object(_) => None
  }
}

///|
/// Construct a `ConfigProvider` that navigates nested JSON objects, arrays, and scalar values.
pub fn ConfigProvider::from_json(json : @json.Json) -> ConfigProvider {
  let lookup_fn = (path : ArrayView[String]) => {
    match cfg_resolve_json(json, path) {
      // A container has no scalar value: scalar reads see it as absent
      // (Effect fromUnknown: a Record/Array node without a value).
      None | Some(Null) | Some(Array(_)) | Some(Object(_)) => Ok(None)
      Some(v) => Ok(cfg_json_scalar_string(v))
    }
  }
  let list_len_fn = (path : ArrayView[String]) => {
    match cfg_resolve_json(json, path) {
      Some(Array(arr)) => Ok(Some(arr.length()))
      _ => Ok(None)
    }
  }
  let map_fn = (path : ArrayView[String]) => {
    match cfg_resolve_json(json, path) {
      Some(Object(obj)) => {
        let out : Map[String, String] = Map([])
        obj.each((k, v) => {
          match cfg_json_scalar_string(v) {
            Some(s) => out[k] = s
            None =>
              match v {
                Null => ()
                _ => out[k] = v.stringify()
              }
          }
        })
        Ok(Some(out))
      }
      _ => Ok(None)
    }
  }
  let keys_fn = (path : ArrayView[String]) => {
    match cfg_resolve_json(json, path) {
      Some(Object(obj)) => Ok(Some(obj.keys().collect()))
      _ => Ok(None)
    }
  }
  cfg_make_provider(lookup_fn, list_len_fn, map_fn, keys_fn)
}

///|
/// Transform path segments to `CONSTANT_CASE`, mapping e.g. `["db", "maxPool"]` to `["DB", "MAX_POOL"]`
/// (with flat `"DB_MAX_POOL"` fallback for dot-delimited flat providers). Composes in FIFO order with
/// `map_input` / `nested` / `within` so outer prefixes added afterwards are not re-cased.
pub fn ConfigProvider::constant_case(self : ConfigProvider) -> ConfigProvider {
  let segs = self.map_input(path => {
    let out : Array[String] = Array(capacity=path.length())
    for seg in path {
      out.push(cfg_segment_constant_case(seg))
    }
    out
  })
  let flat = self.map_input(path => {
    if path.length() <= 1 {
      let out : Array[String] = Array(capacity=path.length())
      for seg in path {
        out.push(cfg_segment_constant_case(seg))
      }
      out
    } else {
      let sb = StringBuilder()
      for i in 0..<path.length() {
        if i > 0 {
          sb.write_char('_')
        }
        sb.write_string(cfg_segment_constant_case(path[i]))
      }
      [sb.to_string()]
    }
  })
  segs.or_else(flat)
}

///|
/// Transform path segments to `kebab-case`, mapping e.g. `["db", "maxPool"]` to `["db", "max-pool"]`
/// (with flat `"db-max-pool"` fallback). Composes in FIFO order with `map_input` / `nested` / `within`
/// so outer prefixes added afterwards are not re-cased.
pub fn ConfigProvider::kebab_case(self : ConfigProvider) -> ConfigProvider {
  let segs = self.map_input(path => {
    let out : Array[String] = Array(capacity=path.length())
    for seg in path {
      out.push(cfg_segment_kebab_case(seg))
    }
    out
  })
  let flat = self.map_input(path => {
    if path.length() <= 1 {
      let out : Array[String] = Array(capacity=path.length())
      for seg in path {
        out.push(cfg_segment_kebab_case(seg))
      }
      out
    } else {
      let sb = StringBuilder()
      for i in 0..<path.length() {
        if i > 0 {
          sb.write_char('-')
        }
        sb.write_string(cfg_segment_kebab_case(path[i]))
      }
      [sb.to_string()]
    }
  })
  segs.or_else(flat)
}

///|
/// Scope all lookups on this provider under the given leading `prefix` path segments.
pub fn ConfigProvider::within(
  self : ConfigProvider,
  prefix : ArrayView[String],
) -> ConfigProvider {
  let owned_prefix = cfg_copy_path(prefix)
  self.map_input(path => {
    let out : Array[String] = Array(
      capacity=owned_prefix.length() + path.length(),
    )
    for p in owned_prefix {
      out.push(p)
    }
    for s in path {
      out.push(s)
    }
    out
  })
}

///|
/// Chain a `fallback` provider consulted whenever `self` does not find a key (`Ok(None)` or `Missing`).
/// `SourceUnavailable` and `InvalidData` errors from `self` propagate immediately without consulting `fallback`.
/// Later `map_input` / `nested` / `within` transformations distribute across both operands.
pub fn ConfigProvider::or_else(
  self : ConfigProvider,
  fallback : ConfigProvider,
) -> ConfigProvider {
  let lookup_fn = (path : ArrayView[String]) => {
    match (self.lookup_fn)(path) {
      Ok(Some(v)) => Ok(Some(v))
      Ok(None) => (fallback.lookup_fn)(path)
      Err(e1) =>
        if cfg_is_missing_only(e1) {
          match (fallback.lookup_fn)(path) {
            Ok(Some(v)) => Ok(Some(v))
            Ok(None) => Err(e1)
            Err(e2) => Err(Or(e1, e2))
          }
        } else {
          Err(e1)
        }
    }
  }
  let list_len_fn = (path : ArrayView[String]) => {
    match (self.list_len_fn)(path) {
      Ok(Some(n)) => Ok(Some(n))
      Ok(None) => (fallback.list_len_fn)(path)
      Err(e1) =>
        if cfg_is_missing_only(e1) {
          match (fallback.list_len_fn)(path) {
            Ok(Some(n)) => Ok(Some(n))
            Ok(None) => Err(e1)
            Err(e2) => Err(Or(e1, e2))
          }
        } else {
          Err(e1)
        }
    }
  }
  let map_fn = (path : ArrayView[String]) => {
    match (self.map_fn)(path) {
      Ok(Some(m)) => Ok(Some(m))
      Ok(None) => (fallback.map_fn)(path)
      Err(e1) =>
        if cfg_is_missing_only(e1) {
          match (fallback.map_fn)(path) {
            Ok(Some(m)) => Ok(Some(m))
            Ok(None) => Err(e1)
            Err(e2) => Err(Or(e1, e2))
          }
        } else {
          Err(e1)
        }
    }
  }
  let keys_fn = (path : ArrayView[String]) => {
    match (self.keys_fn)(path) {
      Ok(Some(ks)) => Ok(Some(ks))
      Ok(None) => (fallback.keys_fn)(path)
      Err(e1) =>
        if cfg_is_missing_only(e1) {
          match (fallback.keys_fn)(path) {
            Ok(Some(ks)) => Ok(Some(ks))
            Ok(None) => Err(e1)
            Err(e2) => Err(Or(e1, e2))
          }
        } else {
          Err(e1)
        }
    }
  }
  let map_input_fn = (f : (Array[String]) -> Array[String]) => {
    self.map_input(f).or_else(fallback.map_input(f))
  }
  { lookup_fn, list_len_fn, map_fn, keys_fn, map_input_fn, }
}

///|
/// Declarative typed configuration schema producing a value of type `A` from a `ConfigProvider`.
pub struct Config[A] {
  priv run : (ConfigProvider, ArrayView[String]) -> Result[
    (A, Array[String]),
    ConfigError,
  ]
}

///|
/// Load `config` using this provider, returning `Result[A, ConfigError]`.
pub fn[A] ConfigProvider::load(
  self : ConfigProvider,
  config : Config[A],
) -> Result[A, ConfigError] {
  match (config.run)(self, [][:]) {
    Ok((a, _)) => Ok(a)
    Err(e) => Err(e)
  }
}

///|
/// Load `config` using this provider, returning an `@Concurrent.Exit[A, ConfigError]`.
pub fn[A] ConfigProvider::load_exit(
  self : ConfigProvider,
  config : Config[A],
) -> @Concurrent.Exit[A, ConfigError] {
  match self.load(config) {
    Ok(a) => @Concurrent.Exit::succeed(a)
    Err(e) => @Concurrent.Exit::fail(e)
  }
}

///|
/// Always succeed with `value` without consulting the provider.
pub fn[A] Config::succeed(value : A) -> Config[A] {
  { run: (_provider, path) => Ok((value, cfg_copy_path(path))), }
}

///|
/// Always fail with `error` without consulting the provider.
pub fn[A] Config::fail(error : ConfigError) -> Config[A] {
  { run: (_provider, _path) => Err(error), }
}

///|
fn cfg_read_leaf(
  provider : ConfigProvider,
  path : ArrayView[String],
) -> Result[String, ConfigError] {
  match (provider.lookup_fn)(path) {
    Ok(Some(raw)) => Ok(raw)
    Ok(None) =>
      Err(
        Missing(
          cfg_copy_path(path),
          "missing required key '\{cfg_format_path(path)}'",
        ),
      )
    Err(e) => Err(e)
  }
}

///|
fn cfg_read_named_leaf(
  provider : ConfigProvider,
  path : ArrayView[String],
  name : String,
) -> Result[(String, Array[String]), ConfigError] {
  if name.is_empty() && !path.is_empty() {
    let with_empty = cfg_push_path(path, "")
    match (provider.lookup_fn)(with_empty[:]) {
      Ok(Some(raw)) => return Ok((raw, with_empty))
      Err(e) if !cfg_is_missing_only(e) => return Err(e)
      _ => ()
    }
    let cur = cfg_copy_path(path)
    match cfg_read_leaf(provider, cur[:]) {
      Ok(raw) => Ok((raw, cur))
      Err(e) => Err(e)
    }
  } else {
    let full = cfg_push_path(path, name)
    match cfg_read_leaf(provider, full[:]) {
      Ok(raw) => Ok((raw, full))
      Err(e) => Err(e)
    }
  }
}

///|
/// Read a required string value at `name`.
pub fn Config::string(name : String) -> Config[String] {
  { run: (provider, path) => cfg_read_named_leaf(provider, path, name), }
}

///|
fn cfg_parse_int64(raw : String) -> Int64? {
  match cfg_parse_int64_digits(raw) {
    Some(v) => Some(v)
    None =>
      // Effect's Int decodes the number first, so "1e3" and "10.0" are the
      // integer 1000 and 10. Only exactly representable (safe) integers count.
      match cfg_parse_double(raw) {
        Some(d) if d == d.floor() && d.abs() <= 9007199254740991.0 =>
          Some(d.to_int64())
        _ => None
      }
  }
}

///|
fn cfg_parse_int64_digits(s : String) -> Int64? {
  if s.is_empty() {
    return None
  }
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  let mut idx = 0
  let mut neg = false
  if chars[idx] == '-' {
    neg = true
    idx += 1
  } else if chars[idx] == '+' {
    idx += 1
  }
  if idx >= chars.length() {
    return None
  }
  // Accumulate as negative to support Int64::min (-9223372036854775808) cleanly.
  let min_val : Int64 = -9223372036854775807L - 1L
  let limit : Int64 = if neg { min_val } else { -9223372036854775807L }
  let mult_min : Int64 = limit / 10L
  let mut acc : Int64 = 0L
  while idx < chars.length() {
    let c = chars[idx]
    if c < '0' || c > '9' {
      return None
    }
    let digit = (c.to_int() - '0'.to_int()).to_int64()
    if acc < mult_min {
      return None
    }
    acc = acc * 10L
    if acc < limit + digit {
      return None
    }
    acc = acc - digit
    idx += 1
  }
  if neg {
    Some(acc)
  } else {
    Some(-acc)
  }
}

///|
fn cfg_parse_int32(raw : String) -> Int32? {
  match cfg_parse_int64(raw) {
    None => None
    Some(v) =>
      if v < -2147483648L || v > 2147483647L {
        None
      } else {
        Some(v.to_int())
      }
  }
}

///|
/// Whether `s` matches Effect's finite-number string pattern
/// `^[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:[Ee][+-]?\d+)?$` (no surrounding
/// whitespace, no hex, no trailing `.`).
fn cfg_is_finite_number_string(s : String) -> Bool {
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  let n = chars.length()
  let is_digit = (c : Char) => c >= '0' && c <= '9'
  let mut idx = 0
  if idx < n && (chars[idx] == '+' || chars[idx] == '-') {
    idx += 1
  }
  let mut int_digits = 0
  while idx < n && is_digit(chars[idx]) {
    int_digits += 1
    idx += 1
  }
  if idx < n && chars[idx] == '.' {
    idx += 1
    let mut frac_digits = 0
    while idx < n && is_digit(chars[idx]) {
      frac_digits += 1
      idx += 1
    }
    if frac_digits == 0 {
      return false
    }
  } else if int_digits == 0 {
    return false
  }
  if idx < n && (chars[idx] == 'e' || chars[idx] == 'E') {
    idx += 1
    if idx < n && (chars[idx] == '+' || chars[idx] == '-') {
      idx += 1
    }
    let mut exp_digits = 0
    while idx < n && is_digit(chars[idx]) {
      exp_digits += 1
      idx += 1
    }
    if exp_digits == 0 {
      return false
    }
  }
  idx == n
}

///|
/// Decode a finite-number string exactly like Effect's `Schema.Number` string
/// codec (`globalThis.Number` after the finite-number pattern check); the
/// spellings `Infinity`, `-Infinity` and `NaN` are handled by the callers.
fn cfg_parse_double(raw : String) -> Double? {
  if !cfg_is_finite_number_string(raw) {
    return None
  }
  // Normalise to a form every float parser accepts: no leading "+", and a
  // leading "0" before a bare fraction (".5", "-.5").
  let (neg, body) = if raw.has_prefix("-") {
    (true, raw.clamped_view(start=1).to_owned())
  } else if raw.has_prefix("+") {
    (false, raw.clamped_view(start=1).to_owned())
  } else {
    (false, raw)
  }
  let body = if body.has_prefix(".") { "0" + body } else { body }
  let mag = @string.parse_double(body) catch { _ => return None }
  Some(if neg { -mag } else { mag })
}

///|
/// Read a required 32-bit signed integer at `name` (Effect `Config.Int`): the string must
/// be a number in Effect's form (`"42"`, `"1e3"`, `"10.0"`, no surrounding whitespace,
/// no hex) whose value is an integer in the `Int32` range.
pub fn Config::int(name : String) -> Config[Int32] {
  {
    run: (provider, path) => {
      match cfg_read_named_leaf(provider, path, name) {
        Err(e) => Err(e)
        Ok((raw, full)) =>
          match cfg_parse_int32(raw) {
            Some(v) => Ok((v, full))
            None => Err(InvalidData(full, "invalid Int32 value '\{raw}'"))
          }
      }
    },
  }
}

///|
/// Read a required 64-bit signed integer at `name`.
pub fn Config::int64(name : String) -> Config[Int64] {
  {
    run: (provider, path) => {
      match cfg_read_named_leaf(provider, path, name) {
        Err(e) => Err(e)
        Ok((raw, full)) =>
          match cfg_parse_int64(raw) {
            Some(v) => Ok((v, full))
            None => Err(InvalidData(full, "invalid Int64 value '\{raw}'"))
          }
      }
    },
  }
}

///|
/// Read a required floating-point `Double` at `name` (Effect `Config.Number`): a decimal
/// number matching `[+-]?(\d+(\.\d+)?|\.\d+)([Ee][+-]?\d+)?` exactly (no surrounding
/// whitespace, no hex, no trailing `.`), or `Infinity`, `-Infinity` or `NaN` (use `finite`
/// to reject those).
pub fn Config::double(name : String) -> Config[Double] {
  {
    run: (provider, path) => {
      match cfg_read_named_leaf(provider, path, name) {
        Err(e) => Err(e)
        Ok((raw, full)) =>
          match raw {
            // Effect's Number also reads the non-finite spellings.
            "Infinity" => Ok((1.0 / 0.0, full))
            "-Infinity" => Ok((-1.0 / 0.0, full))
            "NaN" => Ok((0.0 / 0.0, full))
            _ =>
              match cfg_parse_double(raw) {
                Some(v) => Ok((v, full))
                None => Err(InvalidData(full, "invalid Double value '\{raw}'"))
              }
          }
      }
    },
  }
}

///|
/// Read a required boolean at `name` (Effect `Config.Boolean`, `Schema.BooleanLiterals`):
/// exactly `true`, `yes`, `on`, `1` or `y` for `true` and `false`, `no`, `off`, `0`
/// or `n` for `false`. Matching is case-sensitive and surrounding whitespace is not trimmed.
pub fn Config::bool(name : String) -> Config[Bool] {
  {
    run: (provider, path) => {
      match cfg_read_named_leaf(provider, path, name) {
        Err(e) => Err(e)
        Ok((raw, full)) =>
          match raw {
            "true" | "yes" | "on" | "1" | "y" => Ok((true, full))
            "false" | "no" | "off" | "0" | "n" => Ok((false, full))
            _ => Err(InvalidData(full, "invalid Bool value '\{raw}'"))
          }
      }
    },
  }
}

///|
/// JavaScript's `\s` (WhiteSpace and LineTerminator code points).
fn cfg_is_js_space(c : Char) -> Bool {
  match c {
    '\t' | '\n' | '\u{0B}' | '\u{0C}' | '\r' | ' ' | '\u{A0}' | '\u{1680}' =>
      true
    '\u{2028}'
    | '\u{2029}'
    | '\u{202F}'
    | '\u{205F}'
    | '\u{3000}'
    | '\u{FEFF}' => true
    _ => c >= '\u{2000}' && c <= '\u{200A}'
  }
}

///|
/// Effect's `Duration.fromInput` for strings: exactly `"Infinity"`, `"-Infinity"` or
/// a match of `^(-?\d+(?:\.\d+)?)\s+(nanos?|micros?|millis?|seconds?|minutes?|hours?|days?|weeks?)$`.
/// The accepted string is normalised to `"<quantity> <unit>"` and its value
/// computed by `@Concurrent.Duration::from_input`.
fn cfg_parse_duration(raw : String) -> @Concurrent.Duration? {
  match raw {
    "Infinity" => return Some(@Concurrent.Duration::infinity())
    "-Infinity" => return Some(@Concurrent.Duration::negative_infinity())
    _ => ()
  }
  let chars = cfg_chars(raw)
  let n = chars.length()
  let is_digit = (c : Char) => c >= '0' && c <= '9'
  let mut idx = 0
  if idx < n && chars[idx] == '-' {
    idx += 1
  }
  let int_start = idx
  while idx < n && is_digit(chars[idx]) {
    idx += 1
  }
  if idx == int_start {
    return None
  }
  if idx < n && chars[idx] == '.' {
    idx += 1
    let frac_start = idx
    while idx < n && is_digit(chars[idx]) {
      idx += 1
    }
    if idx == frac_start {
      return None
    }
  }
  let quantity = cfg_chars_to_string(chars[0:idx])
  let ws_start = idx
  while idx < n && cfg_is_js_space(chars[idx]) {
    idx += 1
  }
  if idx == ws_start {
    return None
  }
  let unit = cfg_chars_to_string(chars[idx:n])
  match unit {
    "nano" | "nanos" | "micro" | "micros" | "milli" | "millis" =>
      @Concurrent.Duration::from_input(quantity + " " + unit)
    "second" | "seconds" | "minute" | "minutes" | "hour" | "hours" =>
      @Concurrent.Duration::from_input(quantity + " " + unit)
    "day" | "days" | "week" | "weeks" =>
      @Concurrent.Duration::from_input(quantity + " " + unit)
    _ => None
  }
}

///|
/// Read a required `@Concurrent.Duration` at `name` (Effect `Config.Duration`,
/// `Schema.DurationFromString`): accepts exactly the strings Effect's `Duration.fromInput`
/// parses, `"<quantity> <unit>"` with a long unit name, such as
/// `"3 seconds"`, `"100 millis"`, `"1.5 hours"`, `"-1 seconds"` and `"Infinity"`.
/// A bare number, a compact unit (`"10s"`, `"250ms"`) or surrounding whitespace is invalid.
pub fn Config::duration(name : String) -> Config[@Concurrent.Duration] {
  {
    run: (provider, path) => {
      match cfg_read_named_leaf(provider, path, name) {
        Err(e) => Err(e)
        Ok((raw, full)) =>
          match cfg_parse_duration(raw) {
            Some(d) => Ok((d, full))
            None => Err(InvalidData(full, "invalid Duration value '\{raw}'"))
          }
      }
    },
  }
}

///|
/// Read a required `@Data.ByteSize` at `name` (Effect `Config.ByteSize`,
/// `ByteSize.fromString`) using the exact `@Data.ByteSize::from_string`: a non-negative
/// decimal quantity, optional whitespace and a case-sensitive unit (`B`, `kB`, `MiB`,
/// `gigabytes`, ...). A bare number without a unit, an unknown unit (`"1KB"`) or a
/// quantity that is not a whole number of bytes is invalid.
pub fn Config::byte_size(name : String) -> Config[@Data.ByteSize] {
  {
    run: (provider, path) => {
      match cfg_read_named_leaf(provider, path, name) {
        Err(e) => Err(e)
        Ok((raw, full)) => {
          let bs = @Data.ByteSize::from_string(raw) catch {
            e =>
              return Err(
                InvalidData(full, "invalid ByteSize value '\{raw}': \{e}"),
              )
          }
          Ok((bs, full))
        }
      }
    },
  }
}

///|
/// Read a required secret string wrapped in `Redacted[String]` at `name`.
pub fn Config::redacted(name : String) -> Config[Redacted[String]] {
  Config::string(name).map(s => Redacted::make(s))
}

///|
/// Read a required string at `name` constrained to one of the `allowed` literal values.
pub fn Config::literal(
  name : String,
  allowed : ArrayView[String],
) -> Config[String] {
  let valid = cfg_copy_path(allowed)
  {
    run: (provider, path) => {
      match cfg_read_named_leaf(provider, path, name) {
        Err(e) => Err(e)
        Ok((raw, full)) => {
          for candidate in valid {
            if raw == candidate {
              return Ok((raw, full))
            }
          }
          Err(
            InvalidData(full, "value '\{raw}' is not one of allowed literals"),
          )
        }
      }
    },
  }
}

///|
fn cfg_single_value_provider(
  val : String,
  expected_len : Int32,
) -> ConfigProvider {
  cfg_make_provider(
    path => if path.length() == expected_len { Ok(Some(val)) } else { Ok(None) },
    _path => Ok(None),
    _path => Ok(None),
    _path => Ok(None),
  )
}

///|
/// Read an array of strings at `name` from either a JSON array or a `delim`-separated string
/// (defaults to `","`). As in Effect's `Config.Array`, `""` is the empty array and the
/// separated items are kept as-is (not trimmed).
pub fn Config::string_array(
  name : String,
  delim~ : String = ",",
) -> Config[Array[String]] {
  Config::array_of(name, Config::string(""), delim~)
}

///|
/// Read an array of items parsed by `item` at `name`, supporting both native JSON arrays and `delim`-separated strings.
pub fn[A] Config::array_of(
  name : String,
  item : Config[A],
  delim~ : String = ",",
) -> Config[Array[A]] {
  {
    run: (provider, path) => {
      let full = cfg_append_path(path, name)
      // A value at the path wins over indexed children (Effect reads the
      // separated string form first).
      let leaf = match (provider.lookup_fn)(full[:]) {
        Ok(v) => v
        Err(e) if cfg_is_missing_only(e) => None
        Err(e) => return Err(e)
      }
      match leaf {
        None =>
          match (provider.list_len_fn)(full[:]) {
            Err(e) => Err(e)
            Ok(Some(len)) => {
              let values : Array[A] = []
              let mut combined_err : ConfigError? = None
              for i in 0..<len {
                let elem_path = cfg_push_path(full[:], i.to_string())
                match (item.run)(provider, elem_path[:]) {
                  Ok((v, _)) => values.push(v)
                  Err(e) => {
                    // The array exists, so a missing element is invalid data.
                    let e = cfg_missing_as_invalid(e)
                    combined_err = match combined_err {
                      None => Some(e)
                      Some(prev) => Some(And(prev, e))
                    }
                  }
                }
              }
              match combined_err {
                Some(err) => Err(err)
                None => Ok((values, full))
              }
            }
            Ok(None) =>
              Err(
                Missing(
                  full,
                  "missing required key '\{cfg_format_path(full[:])}'",
                ),
              )
          }
        Some(raw) => {
          // Effect's SchemaGetter.split: "" is the empty array, otherwise the
          // string is split on the separator as-is (items are not trimmed).
          if raw.is_empty() {
            return Ok(([], full))
          }
          let parts = cfg_js_split(raw, delim)
          let values : Array[A] = []
          let mut combined_err : ConfigError? = None
          for i in 0..<parts.length() {
            let piece = parts[i]
            let elem_path = cfg_push_path(full[:], i.to_string())
            match
              (item.run)(
                cfg_single_value_provider(piece, elem_path.length()),
                elem_path[:],
              ) {
              Ok((v, _)) => values.push(v)
              Err(e) =>
                combined_err = match combined_err {
                  None => Some(e)
                  Some(prev) => Some(And(prev, e))
                }
            }
          }
          match combined_err {
            Some(err) => Err(err)
            None => Ok((values, full))
          }
        }
      }
    },
  }
}

///|
fn cfg_missing_as_invalid(err : ConfigError) -> ConfigError {
  match err {
    Missing(path, msg) => InvalidData(path, msg)
    And(l, r) => And(cfg_missing_as_invalid(l), cfg_missing_as_invalid(r))
    Or(l, r) => Or(cfg_missing_as_invalid(l), cfg_missing_as_invalid(r))
    InvalidData(_, _) | SourceUnavailable(_) => err
  }
}

///|
/// Read a nested string key-value map at `name`.
pub fn Config::map_of(name : String) -> Config[Map[String, String]] {
  {
    run: (provider, path) => {
      let full = cfg_append_path(path, name)
      match (provider.map_fn)(full[:]) {
        Ok(Some(m)) => Ok((m, full))
        Ok(None) =>
          Err(
            Missing(
              full,
              "missing map entries at '\{cfg_format_path(full[:])}'",
            ),
          )
        Err(e) => Err(e)
      }
    },
  }
}

///|
fn cfg_split_first(input : String, delim : String) -> (String, String)? {
  if delim.is_empty() {
    return None
  }
  let sc = cfg_chars(input)
  let dc = cfg_chars(delim)
  let slen = sc.length()
  let dlen = dc.length()
  let mut i = 0
  while i + dlen <= slen {
    let mut matched = true
    for j in 0..<dlen {
      if sc[i + j] != dc[j] {
        matched = false
        break
      }
    }
    if matched {
      return Some(
        (cfg_chars_to_string(sc[0:i]), cfg_chars_to_string(sc[i + dlen:slen])),
      )
    }
    i += 1
  }
  None
}

///|
/// Split `input` on `delim` like JavaScript's `String.prototype.split`: an empty
/// delimiter splits into single characters.
fn cfg_js_split(input : String, delim : String) -> Array[String] {
  if delim.is_empty() {
    let out : Array[String] = []
    for c in input {
      out.push(c.to_string())
    }
    return out
  }
  cfg_split_delim(input, delim)
}

///|
/// Effect's `SchemaGetter.splitKeyValue`: split `input` into entries on
/// `separator`; entries without `key_value_separator` are skipped, keys and values
/// are trimmed only when `trim` is set, entries with an empty key (or, unless
/// `keep_empty_values`, an empty value) are skipped, and a later duplicate key
/// overwrites an earlier one.
fn cfg_split_key_value(
  input : String,
  separator : String,
  key_value_separator : String,
  trim : Bool,
  keep_empty_values : Bool,
) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  for pair in cfg_js_split(input, separator) {
    let (raw_k, raw_v) = if key_value_separator.is_empty() {
      // JavaScript: pair.slice(0, 1) and pair.slice(1, 2).
      let chars = cfg_chars(pair)
      let k = if chars.length() >= 1 { chars[0].to_string() } else { "" }
      let v = if chars.length() >= 2 { chars[1].to_string() } else { "" }
      (k, v)
    } else {
      match cfg_split_first(pair, key_value_separator) {
        Some(kv) => kv
        None => continue
      }
    }
    let k = if trim { cfg_trim(raw_k) } else { raw_k }
    let v = if trim { cfg_trim(raw_v) } else { raw_v }
    if k.is_empty() || (v.is_empty() && !keep_empty_values) {
      continue
    }
    out.push((k, v))
  }
  out
}

///|
/// Read a typed key-value record at `name` whose values are parsed by `value`
/// (Effect `Config.Record`), supporting both structural provider records (JSON
/// objects, env var prefixes) and delimited `key=value` strings. For string input
/// (Effect `SchemaGetter.splitKeyValue`) the string is split on `separator`
/// (default `","`) and each entry on the first `key_value_separator` (default
/// `"="`); entries without the key-value separator are skipped, keys and values
/// are trimmed only with `trim=true`, and entries with an empty key, or with an
/// empty value unless `keep_empty_values=true`, are skipped.
pub fn[A] Config::record_of(
  name : String,
  value : Config[A],
  separator~ : String = ",",
  key_value_separator~ : String = "=",
  trim~ : Bool = false,
  keep_empty_values~ : Bool = false,
) -> Config[Map[String, A]] {
  {
    run: (provider, path) => {
      let full = cfg_append_path(path, name)
      match (provider.keys_fn)(full[:]) {
        Err(e) => Err(e)
        Ok(Some(keys)) => {
          let out : Map[String, A] = Map([])
          let mut combined_err : ConfigError? = None
          for k in keys {
            let elem_path = cfg_push_path(full[:], k)
            match (value.run)(provider, elem_path[:]) {
              Ok((v, _)) => out[k] = v
              Err(e) => {
                // The record exists, so an entry without a usable value is
                // invalid data.
                let e = cfg_missing_as_invalid(e)
                combined_err = match combined_err {
                  None => Some(e)
                  Some(prev) => Some(And(prev, e))
                }
              }
            }
          }
          match combined_err {
            Some(err) => Err(err)
            None => Ok((out, full))
          }
        }
        Ok(None) =>
          match cfg_read_leaf(provider, full[:]) {
            Err(e) => Err(e)
            Ok(raw) => {
              let entries = cfg_split_key_value(
                raw, separator, key_value_separator, trim, keep_empty_values,
              )
              let out : Map[String, A] = Map([])
              let mut combined_err : ConfigError? = None
              for entry in entries {
                let (k, v_str) = entry
                let elem_path = cfg_push_path(full[:], k)
                match
                  (value.run)(
                    cfg_single_value_provider(v_str, elem_path.length()),
                    elem_path[:],
                  ) {
                  Ok((v, _)) => out[k] = v
                  Err(e) =>
                    combined_err = match combined_err {
                      None => Some(e)
                      Some(prev) => Some(And(prev, e))
                    }
                }
              }
              match combined_err {
                Some(err) => Err(err)
                None => Ok((out, full))
              }
            }
          }
      }
    },
  }
}

///|
/// Make this config optional: missing keys resolve to `None`, while parse/validation errors still fail.
pub fn[A] Config::option(self : Config[A]) -> Config[A?] {
  {
    run: (provider, path) => {
      match (self.run)(provider, path) {
        Ok((v, leaf_path)) => Ok((Some(v), leaf_path))
        Err(e) =>
          if cfg_is_missing_only(e) {
            let p = match e {
              Missing(mp, _) => mp
              _ => cfg_copy_path(path)
            }
            Ok((None, p))
          } else {
            Err(e)
          }
      }
    },
  }
}

///|
/// Supply a fallback `default_value` when keys are missing, while preserving parse/validation errors.
pub fn[A] Config::with_default(
  self : Config[A],
  default_value : A,
) -> Config[A] {
  {
    run: (provider, path) => {
      match (self.run)(provider, path) {
        Ok((v, leaf_path)) => Ok((v, leaf_path))
        Err(e) =>
          if cfg_is_missing_only(e) {
            let p = match e {
              Missing(mp, _) => mp
              _ => cfg_copy_path(path)
            }
            Ok((default_value, p))
          } else {
            Err(e)
          }
      }
    },
  }
}

///|
/// Try `self`, falling back to `fallback` when `self` fails with any error: missing data,
/// invalid data or an unavailable source (Effect `Config.orElse`; use `with_default` or
/// `option` to recover from missing data only). When both fail the error is
/// `Or(self_error, fallback_error)`, which counts as missing exactly when the fallback's
/// error does.
pub fn[A] Config::or_else(self : Config[A], fallback : Config[A]) -> Config[A] {
  {
    run: (provider, path) => {
      match (self.run)(provider, path) {
        Ok((v, leaf_path)) => Ok((v, leaf_path))
        Err(e1) =>
          match (fallback.run)(provider, path) {
            Ok((v, leaf_path)) => Ok((v, leaf_path))
            Err(e2) => Err(Or(e1, e2))
          }
      }
    },
  }
}

///|
/// Transform the loaded value of this config with `f`.
pub fn[A, B] Config::map(self : Config[A], f : (A) -> B) -> Config[B] {
  {
    run: (provider, path) => {
      match (self.run)(provider, path) {
        Ok((v, leaf_path)) => Ok((f(v), leaf_path))
        Err(e) => Err(e)
      }
    },
  }
}

///|
/// Transform the loaded value of this config with a fallible parser `f`, turning `Err(msg)` into `ConfigError::InvalidData` at the full leaf path.
pub fn[A, B] Config::map_or_fail(
  self : Config[A],
  f : (A) -> Result[B, String],
) -> Config[B] {
  {
    run: (provider, path) => {
      match (self.run)(provider, path) {
        Err(e) => Err(e)
        Ok((v, leaf_path)) =>
          match f(v) {
            Ok(b) => Ok((b, leaf_path))
            Err(msg) => Err(InvalidData(leaf_path, msg))
          }
      }
    },
  }
}

///|
/// Validate the loaded value with `predicate`, failing with `ConfigError::InvalidData` at the full leaf path carrying `message` if false.
pub fn[A] Config::validate(
  self : Config[A],
  message : String,
  predicate : (A) -> Bool,
) -> Config[A] {
  {
    run: (provider, path) => {
      match (self.run)(provider, path) {
        Err(e) => Err(e)
        Ok((v, leaf_path)) =>
          if predicate(v) {
            Ok((v, leaf_path))
          } else {
            Err(InvalidData(leaf_path, message))
          }
      }
    },
  }
}

///|
/// Scope this config under a nested `prefix` path segment (preserving empty segments).
pub fn[A] Config::nested(self : Config[A], prefix : String) -> Config[A] {
  {
    run: (provider, path) => {
      let nested_path = cfg_push_path(path, prefix)
      (self.run)(provider, nested_path[:])
    },
  }
}

///|
/// Combine two configs, accumulating BOTH errors into `ConfigError::And` if both fail.
pub fn[A, B] Config::zip(self : Config[A], other : Config[B]) -> Config[(A, B)] {
  {
    run: (provider, path) => {
      match ((self.run)(provider, path), (other.run)(provider, path)) {
        (Ok((a, _)), Ok((b, _))) => Ok(((a, b), cfg_copy_path(path)))
        (Err(e1), Err(e2)) => Err(And(e1, e2))
        (Err(e1), Ok(_)) => Err(e1)
        (Ok(_), Err(e2)) => Err(e2)
      }
    },
  }
}

///|
/// Combine three configs into a 3-tuple, accumulating all failures with `ConfigError::And`.
pub fn[A, B, C] Config::zip3(
  self : Config[A],
  second : Config[B],
  third : Config[C],
) -> Config[(A, B, C)] {
  self.zip(second).zip(third).map(p => (p.0.0, p.0.1, p.1))
}

///|
/// Combine four configs into a 4-tuple, accumulating all failures with `ConfigError::And`.
pub fn[A, B, C, D] Config::zip4(
  self : Config[A],
  second : Config[B],
  third : Config[C],
  fourth : Config[D],
) -> Config[(A, B, C, D)] {
  self
  .zip(second)
  .zip(third)
  .zip(fourth)
  .map(p => (p.0.0.0, p.0.0.1, p.0.1, p.1))
}

///|
/// Load this config from `provider`, returning `Result[A, ConfigError]`.
pub fn[A] Config::load(
  self : Config[A],
  provider : ConfigProvider,
) -> Result[A, ConfigError] {
  provider.load(self)
}

///|
/// Load this config from `provider`, returning `@Concurrent.Exit[A, ConfigError]`.
pub fn[A] Config::load_exit(
  self : Config[A],
  provider : ConfigProvider,
) -> @Concurrent.Exit[A, ConfigError] {
  provider.load_exit(self)
}
