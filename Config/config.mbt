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
    Or(l, r) => cfg_is_missing_only(l) && cfg_is_missing_only(r)
    InvalidData(_, _) | SourceUnavailable(_) => false
  }
}

///|
/// Configuration source capable of resolving nested keys, arrays, and maps.
pub struct ConfigProvider {
  priv lookup_fn : (ArrayView[String]) -> Result[String?, ConfigError]
  priv list_len_fn : (ArrayView[String]) -> Result[Int32?, ConfigError]
  priv map_fn : (ArrayView[String]) -> Result[Map[String, String]?, ConfigError]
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
fn cfg_append_path(path : ArrayView[String], segment : String) -> Array[String] {
  if segment.is_empty() {
    return cfg_copy_path(path)
  }
  let out : Array[String] = Array(capacity=path.length() + 1)
  for s in path {
    out.push(s)
  }
  out.push(segment)
  out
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
  { lookup_fn, list_len_fn, map_fn, }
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
      None | Some(Null) => Ok(None)
      Some(Array(_)) | Some(Object(_)) =>
        Err(
          InvalidData(
            cfg_copy_path(path),
            "expected scalar JSON value, got container",
          ),
        )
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
  { lookup_fn, list_len_fn, map_fn, }
}

///|
/// Transform path segments to `CONSTANT_CASE`, mapping e.g. `["db", "maxPool"]` to `"DB_MAX_POOL"`
/// (with segment-by-segment `["DB", "MAX_POOL"]` fallback for nested providers).
pub fn ConfigProvider::constant_case(self : ConfigProvider) -> ConfigProvider {
  let to_joined = (path : ArrayView[String]) => {
    let sb = StringBuilder()
    for i in 0..<path.length() {
      if i > 0 {
        sb.write_char('_')
      }
      sb.write_string(cfg_segment_constant_case(path[i]))
    }
    [sb.to_string()]
  }
  let to_segments = (path : ArrayView[String]) => {
    let out : Array[String] = Array(capacity=path.length())
    for seg in path {
      out.push(cfg_segment_constant_case(seg))
    }
    out
  }
  let lookup_fn = (path : ArrayView[String]) => {
    if path.is_empty() {
      return (self.lookup_fn)(path)
    }
    let flat = to_joined(path)
    match (self.lookup_fn)(flat[:]) {
      Ok(Some(v)) => Ok(Some(v))
      Ok(None) =>
        if path.length() > 1 {
          let segs = to_segments(path)
          (self.lookup_fn)(segs[:])
        } else {
          Ok(None)
        }
      Err(e) => Err(e)
    }
  }
  let list_len_fn = (path : ArrayView[String]) => {
    if path.is_empty() {
      return (self.list_len_fn)(path)
    }
    let flat = to_joined(path)
    match (self.list_len_fn)(flat[:]) {
      Ok(Some(n)) => Ok(Some(n))
      Ok(None) =>
        if path.length() > 1 {
          let segs = to_segments(path)
          (self.list_len_fn)(segs[:])
        } else {
          Ok(None)
        }
      Err(e) => Err(e)
    }
  }
  let map_fn = (path : ArrayView[String]) => {
    if path.is_empty() {
      return (self.map_fn)(path)
    }
    let flat = to_joined(path)
    match (self.map_fn)(flat[:]) {
      Ok(Some(m)) => Ok(Some(m))
      Ok(None) =>
        if path.length() > 1 {
          let segs = to_segments(path)
          (self.map_fn)(segs[:])
        } else {
          Ok(None)
        }
      Err(e) => Err(e)
    }
  }
  { lookup_fn, list_len_fn, map_fn, }
}

///|
/// Transform path segments to `kebab-case`, mapping e.g. `["db", "maxPool"]` to `["db", "max-pool"]`
/// (with flat `"db-max-pool"` fallback).
pub fn ConfigProvider::kebab_case(self : ConfigProvider) -> ConfigProvider {
  let to_segments = (path : ArrayView[String]) => {
    let out : Array[String] = Array(capacity=path.length())
    for seg in path {
      out.push(cfg_segment_kebab_case(seg))
    }
    out
  }
  let to_joined = (path : ArrayView[String]) => {
    let sb = StringBuilder()
    for i in 0..<path.length() {
      if i > 0 {
        sb.write_char('-')
      }
      sb.write_string(cfg_segment_kebab_case(path[i]))
    }
    [sb.to_string()]
  }
  let lookup_fn = (path : ArrayView[String]) => {
    if path.is_empty() {
      return (self.lookup_fn)(path)
    }
    let segs = to_segments(path)
    match (self.lookup_fn)(segs[:]) {
      Ok(Some(v)) => Ok(Some(v))
      Ok(None) =>
        if path.length() > 1 {
          let flat = to_joined(path)
          (self.lookup_fn)(flat[:])
        } else {
          Ok(None)
        }
      Err(e) => Err(e)
    }
  }
  let list_len_fn = (path : ArrayView[String]) => {
    if path.is_empty() {
      return (self.list_len_fn)(path)
    }
    let segs = to_segments(path)
    match (self.list_len_fn)(segs[:]) {
      Ok(Some(n)) => Ok(Some(n))
      Ok(None) =>
        if path.length() > 1 {
          let flat = to_joined(path)
          (self.list_len_fn)(flat[:])
        } else {
          Ok(None)
        }
      Err(e) => Err(e)
    }
  }
  let map_fn = (path : ArrayView[String]) => {
    if path.is_empty() {
      return (self.map_fn)(path)
    }
    let segs = to_segments(path)
    match (self.map_fn)(segs[:]) {
      Ok(Some(m)) => Ok(Some(m))
      Ok(None) =>
        if path.length() > 1 {
          let flat = to_joined(path)
          (self.map_fn)(flat[:])
        } else {
          Ok(None)
        }
      Err(e) => Err(e)
    }
  }
  { lookup_fn, list_len_fn, map_fn, }
}

///|
/// Scope all lookups on this provider under the given leading `prefix` path segments.
pub fn ConfigProvider::within(
  self : ConfigProvider,
  prefix : ArrayView[String],
) -> ConfigProvider {
  let owned_prefix = cfg_copy_path(prefix)
  let prepend = (path : ArrayView[String]) => {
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
  }
  {
    lookup_fn: path => {
      let full = prepend(path)
      (self.lookup_fn)(full[:])
    },
    list_len_fn: path => {
      let full = prepend(path)
      (self.list_len_fn)(full[:])
    },
    map_fn: path => {
      let full = prepend(path)
      (self.map_fn)(full[:])
    },
  }
}

///|
/// Chain a `fallback` provider consulted whenever `self` does not find a key or encounters an error.
pub fn ConfigProvider::or_else(
  self : ConfigProvider,
  fallback : ConfigProvider,
) -> ConfigProvider {
  let lookup_fn = (path : ArrayView[String]) => {
    match (self.lookup_fn)(path) {
      Ok(Some(v)) => Ok(Some(v))
      Ok(None) => (fallback.lookup_fn)(path)
      Err(e1) =>
        match (fallback.lookup_fn)(path) {
          Ok(Some(v)) => Ok(Some(v))
          Ok(None) => Err(e1)
          Err(e2) => Err(Or(e1, e2))
        }
    }
  }
  let list_len_fn = (path : ArrayView[String]) => {
    match (self.list_len_fn)(path) {
      Ok(Some(n)) => Ok(Some(n))
      Ok(None) => (fallback.list_len_fn)(path)
      Err(e1) =>
        match (fallback.list_len_fn)(path) {
          Ok(Some(n)) => Ok(Some(n))
          Ok(None) => Err(e1)
          Err(e2) => Err(Or(e1, e2))
        }
    }
  }
  let map_fn = (path : ArrayView[String]) => {
    match (self.map_fn)(path) {
      Ok(Some(m)) => Ok(Some(m))
      Ok(None) => (fallback.map_fn)(path)
      Err(e1) =>
        match (fallback.map_fn)(path) {
          Ok(Some(m)) => Ok(Some(m))
          Ok(None) => Err(e1)
          Err(e2) => Err(Or(e1, e2))
        }
    }
  }
  { lookup_fn, list_len_fn, map_fn, }
}

///|
/// Declarative typed configuration schema producing a value of type `A` from a `ConfigProvider`.
pub struct Config[A] {
  priv run : (ConfigProvider, ArrayView[String]) -> Result[A, ConfigError]
}

///|
/// Load `config` using this provider, returning `Result[A, ConfigError]`.
pub fn[A] ConfigProvider::load(
  self : ConfigProvider,
  config : Config[A],
) -> Result[A, ConfigError] {
  (config.run)(self, [][:])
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
  { run: (_provider, _path) => Ok(value), }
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
/// Read a required string value at `name`.
pub fn Config::string(name : String) -> Config[String] {
  {
    run: (provider, path) => {
      let full = cfg_append_path(path, name)
      cfg_read_leaf(provider, full[:])
    },
  }
}

///|
fn cfg_parse_int64(raw : String) -> Int64? {
  let s = cfg_trim(raw)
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
fn cfg_pow10(exp : Int32) -> Double {
  let mut result = 1.0
  let mut base = 10.0
  let mut e = if exp < 0 { -exp } else { exp }
  while e > 0 {
    if e % 2 == 1 {
      result = result * base
    }
    base = base * base
    e = e / 2
  }
  if exp < 0 {
    1.0 / result
  } else {
    result
  }
}

///|
fn cfg_parse_double(raw : String) -> Double? {
  let s = cfg_trim(raw)
  if s.is_empty() {
    return None
  }
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  let n = chars.length()
  let mut idx = 0
  let mut sign = 1.0
  if chars[idx] == '-' {
    sign = -1.0
    idx += 1
  } else if chars[idx] == '+' {
    idx += 1
  }
  let mut mantissa = 0.0
  let mut int_digits = 0
  while idx < n && chars[idx] >= '0' && chars[idx] <= '9' {
    mantissa = mantissa * 10.0 +
      (chars[idx].to_int() - '0'.to_int()).to_double()
    int_digits += 1
    idx += 1
  }
  let mut frac_digits = 0
  if idx < n && chars[idx] == '.' {
    idx += 1
    while idx < n && chars[idx] >= '0' && chars[idx] <= '9' {
      mantissa = mantissa * 10.0 +
        (chars[idx].to_int() - '0'.to_int()).to_double()
      frac_digits += 1
      idx += 1
    }
  }
  if int_digits == 0 && frac_digits == 0 {
    return None
  }
  let mut exp_val = 0
  if idx < n && (chars[idx] == 'e' || chars[idx] == 'E') {
    idx += 1
    let mut exp_neg = false
    if idx < n && chars[idx] == '-' {
      exp_neg = true
      idx += 1
    } else if idx < n && chars[idx] == '+' {
      idx += 1
    }
    let mut exp_digits = 0
    while idx < n && chars[idx] >= '0' && chars[idx] <= '9' {
      if exp_val < 10000 {
        exp_val = exp_val * 10 + (chars[idx].to_int() - '0'.to_int())
      }
      exp_digits += 1
      idx += 1
    }
    if exp_digits == 0 {
      return None
    }
    if exp_neg {
      exp_val = -exp_val
    }
  }
  if idx != n {
    return None
  }
  let total_exp = exp_val - frac_digits
  let mag = if total_exp == 0 {
    mantissa
  } else if total_exp > 0 {
    mantissa * cfg_pow10(total_exp)
  } else {
    mantissa / cfg_pow10(-total_exp)
  }
  let res = sign * mag
  if res != res {
    None
  } else {
    Some(res)
  }
}

///|
/// Read a required 32-bit signed integer at `name`.
pub fn Config::int(name : String) -> Config[Int32] {
  {
    run: (provider, path) => {
      let full = cfg_append_path(path, name)
      match cfg_read_leaf(provider, full[:]) {
        Err(e) => Err(e)
        Ok(raw) =>
          match cfg_parse_int32(raw) {
            Some(v) => Ok(v)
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
      let full = cfg_append_path(path, name)
      match cfg_read_leaf(provider, full[:]) {
        Err(e) => Err(e)
        Ok(raw) =>
          match cfg_parse_int64(raw) {
            Some(v) => Ok(v)
            None => Err(InvalidData(full, "invalid Int64 value '\{raw}'"))
          }
      }
    },
  }
}

///|
/// Read a required floating-point `Double` at `name`.
pub fn Config::double(name : String) -> Config[Double] {
  {
    run: (provider, path) => {
      let full = cfg_append_path(path, name)
      match cfg_read_leaf(provider, full[:]) {
        Err(e) => Err(e)
        Ok(raw) =>
          match cfg_parse_double(raw) {
            Some(v) => Ok(v)
            None => Err(InvalidData(full, "invalid Double value '\{raw}'"))
          }
      }
    },
  }
}

///|
/// Read a required boolean at `name` (`true`/`1`/`yes`/`on` vs `false`/`0`/`no`/`off`, case-insensitive).
pub fn Config::bool(name : String) -> Config[Bool] {
  {
    run: (provider, path) => {
      let full = cfg_append_path(path, name)
      match cfg_read_leaf(provider, full[:]) {
        Err(e) => Err(e)
        Ok(raw) =>
          match cfg_to_lower(cfg_trim(raw)) {
            "true" | "1" | "yes" | "on" => Ok(true)
            "false" | "0" | "no" | "off" => Ok(false)
            _ => Err(InvalidData(full, "invalid Bool value '\{raw}'"))
          }
      }
    },
  }
}

///|
fn cfg_parse_duration(raw : String) -> @Concurrent.Duration? {
  let trimmed = cfg_trim(raw)
  if trimmed.is_empty() {
    return None
  }
  let lower_full = cfg_to_lower(trimmed)
  if lower_full == "infinity" || lower_full == "inf" {
    return Some(@Concurrent.Duration::infinity())
  }
  let chars : Array[Char] = []
  for c in trimmed {
    chars.push(c)
  }
  let n = chars.length()
  let mut idx = 0
  let mut int_part = 0L
  let mut int_overflow = false
  let mut int_digits = 0
  let max_i64 : Int64 = 9223372036854775807L
  while idx < n && chars[idx] >= '0' && chars[idx] <= '9' {
    let digit = (chars[idx].to_int() - '0'.to_int()).to_int64()
    if !int_overflow {
      if int_part > (max_i64 - digit) / 10L {
        int_overflow = true
        int_part = max_i64
      } else {
        int_part = int_part * 10L + digit
      }
    }
    int_digits += 1
    idx += 1
  }
  let mut has_dot = false
  let mut frac_num = 0.0
  let mut frac_den = 1.0
  let mut frac_digits = 0
  if idx < n && chars[idx] == '.' {
    has_dot = true
    idx += 1
    while idx < n && chars[idx] >= '0' && chars[idx] <= '9' {
      let digit = (chars[idx].to_int() - '0'.to_int()).to_double()
      if frac_digits < 15 {
        frac_num = frac_num * 10.0 + digit
        frac_den = frac_den * 10.0
      }
      frac_digits += 1
      idx += 1
    }
  }
  if int_digits == 0 && frac_digits == 0 {
    return None
  }
  if has_dot && frac_digits == 0 {
    return None
  }
  while idx < n && cfg_is_ws(chars[idx]) {
    idx += 1
  }
  let unit_sb = StringBuilder()
  while idx < n {
    unit_sb.write_char(chars[idx])
    idx += 1
  }
  let unit = cfg_to_lower(unit_sb.to_string())
  if !has_dot {
    if int_overflow {
      return Some(@Concurrent.Duration::infinity())
    }
    match unit {
      "ns" => Some(@Concurrent.Duration::nanos(int_part))
      "us" | "µs" => Some(@Concurrent.Duration::micros(int_part))
      "" | "ms" => Some(@Concurrent.Duration::millis(int_part))
      "s" | "sec" => Some(@Concurrent.Duration::seconds(int_part))
      "m" | "min" => Some(@Concurrent.Duration::minutes(int_part))
      "h" | "hr" => Some(@Concurrent.Duration::hours(int_part))
      "d" | "day" => Some(@Concurrent.Duration::days(int_part))
      _ => None
    }
  } else {
    let unit_nanos_f : Double? = match unit {
      "ns" => Some(1.0)
      "us" | "µs" => Some(1_000.0)
      "" | "ms" => Some(1_000_000.0)
      "s" | "sec" => Some(1_000_000_000.0)
      "m" | "min" => Some(60_000_000_000.0)
      "h" | "hr" => Some(3_600_000_000_000.0)
      "d" | "day" => Some(86_400_000_000_000.0)
      _ => None
    }
    match unit_nanos_f {
      None => None
      Some(mult) =>
        if int_overflow {
          Some(@Concurrent.Duration::infinity())
        } else {
          let total_ns = int_part.to_double() * mult +
            frac_num * mult / frac_den
          if total_ns >= 9223372036854775807.0 {
            Some(@Concurrent.Duration::infinity())
          } else {
            Some(@Concurrent.Duration::nanos((total_ns + 0.5).to_int64()))
          }
        }
    }
  }
}

///|
/// Read a required `@Concurrent.Duration` at `name` (supports `ns`, `us`, `ms`, `s`, `m`, `h`, `d`, `infinity`, or millisecond integer fallback).
pub fn Config::duration(name : String) -> Config[@Concurrent.Duration] {
  {
    run: (provider, path) => {
      let full = cfg_append_path(path, name)
      match cfg_read_leaf(provider, full[:]) {
        Err(e) => Err(e)
        Ok(raw) =>
          match cfg_parse_duration(raw) {
            Some(d) => Ok(d)
            None => Err(InvalidData(full, "invalid Duration value '\{raw}'"))
          }
      }
    },
  }
}

///|
/// Read a required `@Data.ByteSize` at `name` using `@Data.ByteSize::parse`.
pub fn Config::byte_size(name : String) -> Config[@Data.ByteSize] {
  {
    run: (provider, path) => {
      let full = cfg_append_path(path, name)
      match cfg_read_leaf(provider, full[:]) {
        Err(e) => Err(e)
        Ok(raw) =>
          match @Data.ByteSize::parse(raw) {
            Some(bs) => Ok(bs)
            None => Err(InvalidData(full, "invalid ByteSize value '\{raw}'"))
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
      let full = cfg_append_path(path, name)
      match cfg_read_leaf(provider, full[:]) {
        Err(e) => Err(e)
        Ok(raw) => {
          for candidate in valid {
            if raw == candidate {
              return Ok(raw)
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
fn cfg_single_value_provider(val : String) -> ConfigProvider {
  {
    lookup_fn: _path => Ok(Some(val)),
    list_len_fn: _path => Ok(None),
    map_fn: _path => Ok(None),
  }
}

///|
/// Read an array of strings at `name` from either a JSON array or a `delim`-separated string (defaults to `","`).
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
      match (provider.list_len_fn)(full[:]) {
        Err(e) => Err(e)
        Ok(Some(len)) => {
          let values : Array[A] = []
          let mut combined_err : ConfigError? = None
          for i in 0..<len {
            let elem_path = cfg_append_path(full[:], i.to_string())
            match (item.run)(provider, elem_path[:]) {
              Ok(v) => values.push(v)
              Err(e) =>
                combined_err = match combined_err {
                  None => Some(e)
                  Some(prev) => Some(And(prev, e))
                }
            }
          }
          match combined_err {
            Some(err) => Err(err)
            None => Ok(values)
          }
        }
        Ok(None) =>
          match cfg_read_leaf(provider, full[:]) {
            Err(e) => Err(e)
            Ok(raw) => {
              let trimmed = cfg_trim(raw)
              if trimmed.is_empty() {
                return Ok([])
              }
              let parts = cfg_split_delim(trimmed, delim)
              let values : Array[A] = []
              let mut combined_err : ConfigError? = None
              for i in 0..<parts.length() {
                let piece = cfg_trim(parts[i])
                let elem_path = cfg_append_path(full[:], i.to_string())
                match
                  (item.run)(cfg_single_value_provider(piece), elem_path[:]) {
                  Ok(v) => values.push(v)
                  Err(e) =>
                    combined_err = match combined_err {
                      None => Some(e)
                      Some(prev) => Some(And(prev, e))
                    }
                }
              }
              match combined_err {
                Some(err) => Err(err)
                None => Ok(values)
              }
            }
          }
      }
    },
  }
}

///|
/// Read a nested string key-value map at `name`.
pub fn Config::map_of(name : String) -> Config[Map[String, String]] {
  {
    run: (provider, path) => {
      let full = cfg_append_path(path, name)
      match (provider.map_fn)(full[:]) {
        Ok(Some(m)) => Ok(m)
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
/// Make this config optional: missing keys resolve to `None`, while parse/validation errors still fail.
pub fn[A] Config::option(self : Config[A]) -> Config[A?] {
  {
    run: (provider, path) => {
      match (self.run)(provider, path) {
        Ok(v) => Ok(Some(v))
        Err(e) => if cfg_is_missing_only(e) { Ok(None) } else { Err(e) }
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
        Ok(v) => Ok(v)
        Err(e) =>
          if cfg_is_missing_only(e) {
            Ok(default_value)
          } else {
            Err(e)
          }
      }
    },
  }
}

///|
/// Try `self`, falling back to `fallback` on any error and combining both failures into `ConfigError::Or`.
pub fn[A] Config::or_else(self : Config[A], fallback : Config[A]) -> Config[A] {
  {
    run: (provider, path) => {
      match (self.run)(provider, path) {
        Ok(v) => Ok(v)
        Err(e1) =>
          match (fallback.run)(provider, path) {
            Ok(v) => Ok(v)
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
        Ok(v) => Ok(f(v))
        Err(e) => Err(e)
      }
    },
  }
}

///|
/// Transform the loaded value of this config with a fallible parser `f`, turning `Err(msg)` into `ConfigError::InvalidData`.
pub fn[A, B] Config::map_or_fail(
  self : Config[A],
  f : (A) -> Result[B, String],
) -> Config[B] {
  {
    run: (provider, path) => {
      match (self.run)(provider, path) {
        Err(e) => Err(e)
        Ok(v) =>
          match f(v) {
            Ok(b) => Ok(b)
            Err(msg) => Err(InvalidData(cfg_copy_path(path), msg))
          }
      }
    },
  }
}

///|
/// Validate the loaded value with `predicate`, failing with `ConfigError::InvalidData` carrying `message` if false.
pub fn[A] Config::validate(
  self : Config[A],
  message : String,
  predicate : (A) -> Bool,
) -> Config[A] {
  {
    run: (provider, path) => {
      match (self.run)(provider, path) {
        Err(e) => Err(e)
        Ok(v) =>
          if predicate(v) {
            Ok(v)
          } else {
            Err(InvalidData(cfg_copy_path(path), message))
          }
      }
    },
  }
}

///|
/// Scope this config under a nested `prefix` path segment.
pub fn[A] Config::nested(self : Config[A], prefix : String) -> Config[A] {
  {
    run: (provider, path) => {
      let nested_path = cfg_append_path(path, prefix)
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
        (Ok(a), Ok(b)) => Ok((a, b))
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
