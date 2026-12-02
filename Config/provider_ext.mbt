/// - **Overlay**: higher-order — Effect-v4 node-based `ConfigProvider::make`, process-environment and dotenv providers.

///|
/// One node of a configuration tree as seen by `ConfigProvider::make` (Effect `ConfigProvider.Node`):
/// a terminal string `Value`, a `Record` with known child keys and an optional co-located
/// value, or a `List` (Effect `Array`) with a known length and an optional co-located value.
#derive(Eq, @debug.Debug)
pub(all) enum ConfigNode {
  Value(String)
  Record(Array[String], String?)
  List(Int32, String?)
}

///|
fn cfg_node_value(node : ConfigNode) -> String? {
  match node {
    Value(v) => Some(v)
    Record(_, v) => v
    List(_, v) => v
  }
}

///|
/// Construct a terminal string `Value` node for custom `ConfigProvider::make`
/// implementations (Effect `ConfigProvider.makeValue`).
pub fn ConfigProvider::make_value(value : String) -> ConfigNode {
  Value(value)
}

///|
/// Construct a `Record` node with deduplicated child `keys` and an optional
/// co-located scalar `value` for custom `ConfigProvider::make` implementations
/// (Effect `ConfigProvider.makeRecord`).
pub fn ConfigProvider::make_record(
  keys : ArrayView[String],
  value? : String,
) -> ConfigNode {
  let seen : Map[String, Bool] = Map([])
  let out : Array[String] = []
  for k in keys {
    if !seen.contains(k) {
      seen[k] = true
      out.push(k)
    }
  }
  Record(out, value)
}

///|
/// Construct an array (`List`) node with non-negative `length` and an optional
/// co-located scalar `value` for custom `ConfigProvider::make` implementations
/// (Effect `ConfigProvider.makeArray`).
pub fn ConfigProvider::make_array(
  length : Int32,
  value? : String,
) -> ConfigNode {
  List(if length < 0 { 0 } else { length }, value)
}

///|
/// Construct a `ConfigProvider` from a single path-to-node lookup function `get`
/// (Effect `ConfigProvider.make`). `get` returns `Ok(None)` when nothing exists at the
/// path and `Err(SourceUnavailable(..))` only for real source failures.
pub fn ConfigProvider::make(
  get : (ArrayView[String]) -> Result[ConfigNode?, ConfigError],
) -> ConfigProvider {
  let lookup_fn = (path : ArrayView[String]) => {
    match get(path) {
      Ok(Some(node)) => Ok(cfg_node_value(node))
      Ok(None) => Ok(None)
      Err(e) => Err(e)
    }
  }
  let list_len_fn = (path : ArrayView[String]) => {
    match get(path) {
      Ok(Some(List(n, _))) => Ok(Some(n))
      Ok(_) => Ok(None)
      Err(e) => Err(e)
    }
  }
  let map_fn = (path : ArrayView[String]) => {
    match get(path) {
      Ok(Some(Record(keys, _))) => {
        let out : Map[String, String] = Map([])
        for key in keys {
          let child = cfg_push_path(path, key)
          match get(child[:]) {
            Ok(Some(node)) =>
              match cfg_node_value(node) {
                Some(v) => out[key] = v
                None => ()
              }
            Ok(None) => ()
            Err(e) => return Err(e)
          }
        }
        Ok(Some(out))
      }
      Ok(_) => Ok(None)
      Err(e) => Err(e)
    }
  }
  let keys_fn = (path : ArrayView[String]) => {
    match get(path) {
      Ok(Some(Record(keys, _))) => Ok(Some(keys.copy()))
      Ok(_) => Ok(None)
      Err(e) => Err(e)
    }
  }
  cfg_make_provider(lookup_fn, list_len_fn, map_fn, keys_fn)
}

///|
/// Transform every path with `f` before it reaches this provider (Effect
/// `ConfigProvider.mapInput`). Transformations compose in FIFO application order:
/// earlier transformations run first, and `f` receives their output path.
pub fn ConfigProvider::map_input(
  self : ConfigProvider,
  f : (Array[String]) -> Array[String],
) -> ConfigProvider {
  (self.map_input_fn)(f)
}

///|
priv struct EnvTrie {
  children : Map[String, EnvTrie]
}

///|
fn cfg_is_canonical_index(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  let mut first = true
  let mut leading_zero = false
  let mut count = 0
  for c in s {
    if c < '0' || c > '9' {
      return false
    }
    if first && c == '0' {
      leading_zero = true
    }
    first = false
    count += 1
  }
  !(leading_zero && count > 1) && count <= 9
}

///|
/// Construct a `ConfigProvider` from a flat environment-variable map using Effect's
/// conventions (`ConfigProvider.fromEnvRecord`): path segments are joined with `_`, so
/// `["DATABASE", "HOST"]` reads `DATABASE_HOST`; every name is split on `_` to discover
/// child keys; children that are all canonical array indices (`TAGS_0`, `TAGS_1`) form a
/// list; empty values count as missing unless `preserve_empty_strings` is `true`.
pub fn ConfigProvider::from_env_record(
  env : Map[String, String],
  preserve_empty_strings~ : Bool = false,
) -> ConfigProvider {
  let snapshot : Map[String, String] = Map([])
  let root : EnvTrie = { children: Map([]), }
  for name, value in env {
    snapshot[name] = value
    let mut node = root
    for seg in cfg_split_delim(name, "_") {
      node = match node.children.get(seg) {
        Some(child) => child
        None => {
          let child : EnvTrie = { children: Map([]), }
          node.children[seg] = child
          child
        }
      }
    }
  }
  ConfigProvider::make(path => {
    let leaf = if path.is_empty() {
      None
    } else {
      let key = cfg_join_path(path, "_")
      match snapshot.get(key) {
        Some("") => if preserve_empty_strings { Some("") } else { None }
        other => other
      }
    }
    let mut node : EnvTrie? = Some(root)
    for seg in path {
      node = match node {
        Some(n) => n.children.get(seg)
        None => None
      }
    }
    let children : Array[String] = match node {
      Some(n) => n.children.keys().collect()
      None => []
    }
    if children.is_empty() {
      return Ok(leaf.map(v => ConfigNode::Value(v)))
    }
    let mut all_numeric = true
    let mut max_index = 0
    for child in children {
      if cfg_is_canonical_index(child) {
        let idx = cfg_parse_nonneg_index(child).unwrap_or(0)
        if idx > max_index {
          max_index = idx
        }
      } else {
        all_numeric = false
      }
    }
    if all_numeric {
      Ok(Some(List(max_index + 1, leaf)))
    } else {
      Ok(Some(Record(children, leaf)))
    }
  })
}

///|
/// Construct a `ConfigProvider` backed by environment variables (Effect
/// `ConfigProvider.fromEnv`). With no `env` the process environment is read lazily on the
/// first lookup and then cached; pass `env` to supply a fixed record instead. Path
/// conventions are those of `from_env_record`.
pub fn ConfigProvider::from_env(
  env? : Map[String, String],
  preserve_empty_strings~ : Bool = false,
) -> ConfigProvider {
  match env {
    Some(record) =>
      ConfigProvider::from_env_record(record, preserve_empty_strings~)
    None => {
      let cached : Ref[ConfigProvider?] = { val: None, }
      let force = () => {
        match cached.val {
          Some(p) => p
          None => {
            let p = ConfigProvider::from_env_record(
              @env.get_env_vars(),
              preserve_empty_strings~,
            )
            cached.val = Some(p)
            p
          }
        }
      }
      cfg_make_provider(
        path => (force().lookup_fn)(path),
        path => (force().list_len_fn)(path),
        path => (force().map_fn)(path),
        path => (force().keys_fn)(path),
      )
    }
  }
}

///|
fn cfg_chars(s : StringView) -> Array[Char] {
  let out : Array[Char] = []
  for c in s {
    out.push(c)
  }
  out
}

///|
fn cfg_chars_to_string(chars : ArrayView[Char]) -> String {
  let sb = StringBuilder()
  for c in chars {
    sb.write_char(c)
  }
  sb.to_string()
}

///|
fn cfg_is_space(c : Char) -> Bool {
  c == ' ' ||
  c == '\t' ||
  c == '\n' ||
  c == '\r' ||
  c == '\u{0B}' ||
  c == '\u{0C}'
}

///|
fn cfg_is_word(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '_'
}

///|
/// Whether `chars[from..]` up to the end of its line is only whitespace followed by an
/// optional `#` comment; returns the index of the line end when it is.
fn cfg_dotenv_rest_ok(chars : Array[Char], from : Int32) -> Int32? {
  let n = chars.length()
  let mut i = from
  while i < n && chars[i] != '\n' && cfg_is_space(chars[i]) {
    i += 1
  }
  if i < n && chars[i] == '#' {
    while i < n && chars[i] != '\n' {
      i += 1
    }
  }
  if i >= n || chars[i] == '\n' {
    Some(i)
  } else {
    None
  }
}

///|
/// Find the closing `quote` for a quoted dotenv value opening at `open`; with
/// `escapes` a backslash-quote pair does not close the value.
fn cfg_dotenv_close(
  chars : Array[Char],
  open : Int32,
  quote : Char,
  escapes : Bool,
) -> Int32? {
  let n = chars.length()
  let mut i = open + 1
  while i < n {
    let c = chars[i]
    if escapes && c == '\\' && i + 1 < n && chars[i + 1] == quote {
      i += 2
      continue
    }
    if c == quote {
      return Some(i)
    }
    i += 1
  }
  None
}

///|
/// Parse the contents of a `.env` file into an ordered name-to-value map, following the
/// `dotenv` grammar used by Effect: optional `export` prefix, `KEY=value` or `KEY: value`,
/// single / double / backtick quoted values (which may span lines), `#` comments, and
/// `\n` / `\r` escapes expanded inside double quotes. Later duplicates win.
pub fn ConfigProvider::parse_dot_env(
  contents : StringView,
) -> Map[String, String] {
  // normalise line breaks: \r\n and lone \r become \n
  let raw = cfg_chars(contents)
  let chars : Array[Char] = []
  let mut k = 0
  while k < raw.length() {
    if raw[k] == '\r' {
      chars.push('\n')
      if k + 1 < raw.length() && raw[k + 1] == '\n' {
        k += 1
      }
    } else {
      chars.push(raw[k])
    }
    k += 1
  }
  let n = chars.length()
  let out : Map[String, String] = Map([])
  let next_line = (from : Int32) => {
    let mut j = from
    while j < n && chars[j] != '\n' {
      j += 1
    }
    j + 1
  }
  let mut pos = 0
  while pos < n {
    let mut i = pos
    while i < n && cfg_is_space(chars[i]) {
      i += 1
    }
    // optional "export" followed by whitespace
    if i + 6 < n &&
      cfg_chars_to_string(chars[i:i + 6]) == "export" &&
      cfg_is_space(chars[i + 6]) {
      let mut j = i + 6
      while j < n && cfg_is_space(chars[j]) {
        j += 1
      }
      if j < n && (cfg_is_word(chars[j]) || chars[j] == '.' || chars[j] == '-') {
        i = j
      }
    }
    let key_start = i
    while i < n && (cfg_is_word(chars[i]) || chars[i] == '.' || chars[i] == '-') {
      i += 1
    }
    if i == key_start {
      pos = next_line(i)
      continue
    }
    let key = cfg_chars_to_string(chars[key_start:i])
    // separator: optional whitespace then '=', or ':' followed by whitespace
    let mut sep_end = -1
    let mut j = i
    while j < n && cfg_is_space(chars[j]) {
      j += 1
    }
    if j < n && chars[j] == '=' {
      sep_end = j + 1
    } else if i < n &&
      chars[i] == ':' &&
      i + 1 < n &&
      cfg_is_space(chars[i + 1]) {
      sep_end = i + 2
    }
    if sep_end < 0 {
      pos = next_line(i)
      continue
    }
    // value: quoted (possibly multi-line) or the rest of the line up to '#'
    let mut value : String? = None
    let mut line_end = sep_end
    let mut q = sep_end
    while q < n && cfg_is_space(chars[q]) {
      q += 1
    }
    if q < n && (chars[q] == '\'' || chars[q] == '"' || chars[q] == '`') {
      for escapes in [true, false] {
        if value is None &&
          cfg_dotenv_close(chars, q, chars[q], escapes) is Some(close) &&
          cfg_dotenv_rest_ok(chars, close + 1) is Some(end) {
          value = Some(cfg_chars_to_string(chars[q:close + 1]))
          line_end = end
        }
      }
    }
    let text = match value {
      Some(v) => v
      None => {
        let mut e = sep_end
        while e < n && chars[e] != '#' && chars[e] != '\n' {
          e += 1
        }
        line_end = e
        while line_end < n && chars[line_end] != '\n' {
          line_end += 1
        }
        cfg_trim(cfg_chars_to_string(chars[sep_end:e]))
      }
    }
    let tc = cfg_chars(text)
    let double_quoted = tc.length() > 0 && tc[0] == '"'
    let mut inner = if tc.length() >= 2 &&
      (tc[0] == '\'' || tc[0] == '"' || tc[0] == '`') &&
      tc[tc.length() - 1] == tc[0] {
      cfg_chars_to_string(tc[1:tc.length() - 1])
    } else {
      text
    }
    if double_quoted {
      inner = inner
        .replace_all(old="\\n", new="\n")
        .replace_all(old="\\r", new="\r")
    }
    out[key] = inner
    pos = line_end + 1
  }
  out
}

///|
fn cfg_dotenv_interpolate(
  value : String,
  parsed : Map[String, String],
  seen : Array[String],
) -> String {
  let chars = cfg_chars(value)
  let n = chars.length()
  let starts_with = (at : Int32, a : Char, b : Char) => {
    at + 1 < n && chars[at] == a && chars[at + 1] == b
  }
  let result = StringBuilder()
  let mut cursor = 0
  let mut search = 0
  while search < n {
    // next "$" followed by an optional "{" and at least one word character
    let mut m = -1
    let mut name_start = 0
    let mut scan = search
    while scan < n {
      if chars[scan] == '$' {
        let ns = if scan + 1 < n && chars[scan + 1] == '{' {
          scan + 2
        } else {
          scan + 1
        }
        if ns < n && cfg_is_word(chars[ns]) {
          m = scan
          name_start = ns
          break
        }
      }
      scan += 1
    }
    if m < 0 {
      break
    }
    let mut end = name_start
    while end < n && cfg_is_word(chars[end]) {
      end += 1
    }
    if m > 0 && chars[m - 1] == '\\' {
      search = end
      continue
    }
    let name = cfg_chars_to_string(chars[name_start:end])
    let mut default_value = ""
    if starts_with(end, ':', '-') {
      end += 2
      let start = end
      let mut depth = 0
      while end < n {
        if starts_with(end, '$', '{') {
          depth += 1
          end += 1
        } else if chars[end] == '}' {
          if depth == 0 {
            break
          }
          depth -= 1
        }
        end += 1
      }
      if end > n {
        end = n
      }
      default_value = cfg_chars_to_string(chars[start:end])
    }
    if end < n && chars[end] == '}' {
      end += 1
    }
    let expanded = match parsed.get(name) {
      Some(v) if !seen.contains(name) => {
        let next_seen = seen.copy()
        next_seen.push(name)
        cfg_dotenv_interpolate(v, parsed, next_seen)
      }
      _ => ""
    }
    result.write_string(cfg_chars_to_string(chars[cursor:m]))
    if expanded.is_empty() {
      result.write_string(cfg_dotenv_interpolate(default_value, parsed, seen))
    } else {
      result.write_string(expanded)
    }
    cursor = end
    search = end
  }
  result.write_string(cfg_chars_to_string(chars[cursor:]))
  result.to_string()
}

///|
/// Expand dollar references in parsed dotenv values (Effect `expandVariables`): a
/// dollar sign followed by a bare or braced name is replaced by that entry's value, and a
/// braced name may carry a `:-` fallback used when the entry is unset or empty.
/// References resolve against the same map only (never the process environment),
/// cyclic references resolve as unset, and a backslash before the dollar sign keeps it literal.
pub fn ConfigProvider::expand_dot_env(
  parsed : Map[String, String],
) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for key, value in parsed {
    out[key] = cfg_dotenv_interpolate(value, parsed, [key]).replace_all(
      old="\\$",
      new="$",
    )
  }
  out
}

///|
/// Construct a `ConfigProvider` from the text of a `.env` file (Effect
/// `ConfigProvider.fromDotEnvContents`): parses with `parse_dot_env`, optionally expands
/// variable references with `expand_dot_env`, then resolves paths like `from_env_record`.
pub fn ConfigProvider::from_dot_env_contents(
  contents : StringView,
  expand_variables~ : Bool = false,
  preserve_empty_strings~ : Bool = false,
) -> ConfigProvider {
  let parsed = ConfigProvider::parse_dot_env(contents)
  let env = if expand_variables {
    ConfigProvider::expand_dot_env(parsed)
  } else {
    parsed
  }
  ConfigProvider::from_env_record(env, preserve_empty_strings~)
}
