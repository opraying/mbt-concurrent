/// - **Overlay**: builder-values — Compiled `Glob` path matcher (`*`, `**`, `?`, `[...]` classes, nested `{a,b}` braces, escapes, dotfile rules) over `/`-separated paths, no file system access.

///|
priv enum GlobToken {
  GlobTokChar(Char)
  GlobTokAny
  GlobTokStar
  // inclusive code point pairs: [from0, to0, from1, to1, ...]
  GlobTokClass(Array[Int32], Bool)
}

///|
priv enum GlobNode {
  GlobNodeGlobstar
  GlobNodeLiteral(String)
  // tokens, leading_dot
  GlobNodeWildcard(Array[GlobToken], Bool)
  // directory_only; ends one expanded pattern
  GlobNodeEnd(Bool)
}

///|
priv enum GlobBracePart {
  GlobBraceText(String)
  GlobBraceAlt(Array[Array[GlobBracePart]])
}

///|
let glob_max_expansions : Int64 = 10000L

///|
let glob_max_expanded_length : Int64 = 4194304L

///|
let glob_max_brace_depth : Int32 = 64

///|
/// A compiled glob pattern. `pattern()` is the source text and `dot()` records
/// whether wildcards match names that start with `.`. Two globs are equal when
/// both agree.
pub struct Glob {
  priv pattern : String
  priv dot : Bool
  // every brace-expanded pattern's nodes laid out in one array; a match state
  // is an index into `nodes`
  priv nodes : Array[GlobNode]
  priv initial : Array[Bool]
}

///|
pub impl Eq for Glob with fn equal(self, other) {
  self.pattern == other.pattern && self.dot == other.dot
}

///|
pub impl Hash for Glob with fn hash_combine(self, hasher) {
  hasher.combine(self.pattern)
  hasher.combine(self.dot)
}

///|
pub impl ToJson for Glob with fn to_json(self) {
  { "_id": "Glob", "pattern": Json::string(self.pattern), "dot": self.dot }
}

///|
pub extend Glob with ToJson::{to_json}

///|
pub impl Show for Glob with fn output(self, logger) {
  logger.write_string("Glob(")
  logger.write_string(self.to_json().stringify())
  logger.write_string(")")
}

///|
pub extend Glob with Show::{output, to_string}

///|
fn glob_at(chars : Array[Char], i : Int32) -> Int32 {
  if i >= 0 && i < chars.length() {
    chars[i].to_int()
  } else {
    -1
  }
}

///|
fn glob_posix_class(name : String) -> Array[Int32]? {
  match name {
    "alnum" => Some([48, 57, 65, 90, 97, 122])
    "alpha" => Some([65, 90, 97, 122])
    "blank" => Some([0x09, 0x09, 0x20, 0x20])
    "cntrl" => Some([0x00, 0x1f, 0x7f, 0x7f])
    "digit" => Some([48, 57])
    "graph" => Some([0x21, 0x7e])
    "lower" => Some([97, 122])
    "print" => Some([0x20, 0x7e])
    "punct" => Some([0x21, 0x2f, 0x3a, 0x40, 0x5b, 0x60, 0x7b, 0x7e])
    "space" => Some([0x09, 0x0d, 0x20, 0x20])
    "upper" => Some([65, 90])
    "word" => Some([48, 57, 65, 90, 0x5f, 0x5f, 97, 122])
    "xdigit" => Some([48, 57, 65, 70, 97, 102])
    _ => None
  }
}

///|
// `[:name:]` starting at `open`; returns the ranges and the index of the closing `]`.
fn glob_parse_posix_class(
  chars : Array[Char],
  open : Int32,
) -> (Array[Int32], Int32)? {
  let mut i = open + 2
  while i < chars.length() && i <= open + 8 {
    if chars[i] == ':' && glob_at(chars, i + 1) == ']' {
      let name = String::from_array(chars[open + 2:i])
      return match glob_posix_class(name) {
        Some(ranges) => Some((ranges, i + 1))
        None => None
      }
    }
    i += 1
  }
  None
}

///|
// Parses the bracket class opening at `open`; returns its token and the index
// of the closing `]`, or None when it is not a well-formed class.
fn glob_parse_class(chars : Array[Char], open : Int32) -> (GlobToken, Int32)? {
  let len = chars.length()
  let mut i = open + 1
  let negated = glob_at(chars, i) == '!'.to_int() ||
    glob_at(chars, i) == '^'.to_int()
  if negated {
    i += 1
  }
  let ranges : Array[Int32] = []
  let mut first = true
  while i < len {
    let mut ch = chars[i]
    if ch == '/' {
      return None
    }
    if ch == ']' && !first {
      return Some((GlobTokClass(ranges, negated), i))
    }
    if ch == '[' && glob_at(chars, i + 1) == ':'.to_int() {
      if glob_parse_posix_class(chars, i) is Some((posix, end)) {
        for code in posix {
          ranges.push(code)
        }
        i = end + 1
        first = false
        continue
      }
    }
    if ch == '\\' && i + 1 < len {
      i += 1
      ch = chars[i]
    }
    if glob_at(chars, i + 1) == '-'.to_int() &&
      i + 2 < len &&
      chars[i + 2] != ']' {
      let mut next = i + 2
      if chars[next] == '/' {
        return None
      }
      if chars[next] == '\\' && next + 1 < len {
        next += 1
      }
      ranges.push(ch.to_int())
      ranges.push(chars[next].to_int())
      i = next + 1
      first = false
      continue
    }
    ranges.push(ch.to_int())
    ranges.push(ch.to_int())
    i += 1
    first = false
  }
  None
}

///|
fn glob_compile_segment(chars : Array[Char]) -> GlobNode {
  let tokens : Array[GlobToken] = []
  let literal = StringBuilder()
  let mut magic = false
  // once a class fails to close, every later `[` in the segment is literal
  let mut classes = true
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    if ch == '\\' && i + 1 < chars.length() {
      i += 1
      literal.write_char(chars[i])
      tokens.push(GlobTokChar(chars[i]))
    } else if ch == '*' {
      magic = true
      if !(tokens.last() is Some(GlobTokStar)) {
        tokens.push(GlobTokStar)
      }
    } else if ch == '?' {
      magic = true
      tokens.push(GlobTokAny)
    } else if ch == '[' && classes {
      match glob_parse_class(chars, i) {
        None => {
          classes = false
          literal.write_char(ch)
          tokens.push(GlobTokChar(ch))
        }
        Some((token, end)) => {
          magic = true
          tokens.push(token)
          i = end
        }
      }
    } else {
      literal.write_char(ch)
      tokens.push(GlobTokChar(ch))
    }
    i += 1
  }
  if !magic {
    return GlobNodeLiteral(literal.to_string())
  }
  let leading_dot = tokens[0] is GlobTokChar('.')
  GlobNodeWildcard(tokens, leading_dot)
}

///|
// Splits on unescaped `/`, keeping escapes in the segments.
fn glob_split_segments(chars : Array[Char]) -> Array[String] {
  let segments : Array[String] = []
  let mut start = 0
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '\\' {
      i += 1
    } else if chars[i] == '/' {
      segments.push(String::from_array(chars[start:i]))
      start = i + 1
    }
    i += 1
  }
  segments.push(String::from_array(chars[start:]))
  segments
}

///|
fn glob_is_drive_prefix(s : String) -> Bool {
  s.length() >= 2 &&
  s.unsafe_get(1) == ':' &&
  ({
    let c = s.unsafe_get(0)
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
  })
}

///|
fn glob_is_drive(segment : String) -> Bool {
  segment.length() == 2 && glob_is_drive_prefix(segment)
}

///|
// the root of an absolute path: `""` or a drive such as `C:/`
fn glob_is_root(name : String) -> Bool {
  name == "" ||
  (
    name.length() == 3 &&
    name.unsafe_get(2) == '/' &&
    glob_is_drive_prefix(name)
  )
}

///|
// Reject UNC paths rather than collapsing them into local absolute paths.
fn glob_is_unc(path : String) -> Bool {
  path.has_prefix("//") && path.length() > 2 && path.unsafe_get(2) != '/'
}

///|
// Preserve absolute roots and a lone `.`; a trailing `/` or `/.` marks a directory.
fn glob_normalize(raw : Array[String]) -> (Array[String], Bool) {
  let segments : Array[String] = []
  let mut i = 0
  if raw.length() > 1 && (raw[0] == "" || glob_is_drive(raw[0])) {
    segments.push(if raw[0] == "" { "" } else { raw[0] + "/" })
    i = 1
  }
  let mut directory = false
  while i < raw.length() {
    let segment = raw[i]
    if segment == "" || segment == "." {
      directory = i == raw.length() - 1 && segments.length() > 0
    } else {
      segments.push(segment)
      directory = false
    }
    i += 1
  }
  if segments.is_empty() && raw.contains(".") {
    segments.push(".")
  }
  (segments, directory)
}

///|
// Appends the pattern's nodes, or appends nothing when it can match no path.
fn glob_compile_pattern(pattern : String, nodes : Array[GlobNode]) -> Bool {
  if pattern == "" || glob_is_unc(pattern) {
    return false
  }
  let raw = glob_split_segments(pattern.to_array())
  let mut globstar = -1
  for i, segment in raw {
    if segment == "**" && globstar == -1 {
      globstar = i
    }
    if globstar != -1 && i > globstar && (segment == "." || segment == "..") {
      return false
    }
  }
  let (segments, directory) = glob_normalize(raw)
  if segments.is_empty() {
    return false
  }
  for segment in segments {
    if segment != "**" {
      nodes.push(glob_compile_segment(segment.to_array()))
    } else if !(nodes.last() is Some(GlobNodeGlobstar)) {
      nodes.push(GlobNodeGlobstar)
    }
  }
  nodes.push(GlobNodeEnd(directory))
  true
}

///|
// Index expandable brace groups by opening position (value: comma positions
// and the closing position), ignoring bracket classes and escapes.
fn glob_match_brace_groups(
  chars : Array[Char],
) -> Map[Int32, (Array[Int32], Int32)] {
  let groups : Map[Int32, (Array[Int32], Int32)] = Map([])
  let stack : Array[(Int32, Array[Int32])] = []
  let mut classes = true
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    if ch == '\\' {
      i += 1
    } else if ch == '/' {
      classes = true
    } else if ch == '[' && classes {
      match glob_parse_class(chars, i) {
        None => classes = false
        Some((_, end)) => i = end
      }
    } else if ch == '{' {
      stack.push((i, []))
    } else if ch == ',' {
      if stack.last() is Some((_, commas)) {
        commas.push(i)
      }
    } else if ch == '}' {
      if stack.pop() is Some((open, commas)) && commas.length() > 0 {
        groups[open] = (commas, i)
      }
    }
    i += 1
  }
  groups
}

///|
fn glob_parse_brace_sequence(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  groups : Map[Int32, (Array[Int32], Int32)],
  depth : Int32,
) -> Array[GlobBracePart]? {
  if depth > glob_max_brace_depth {
    return None
  }
  let parts : Array[GlobBracePart] = []
  let text = StringBuilder()
  let mut i = start
  while i < end {
    match groups.get(i) {
      None => {
        if chars[i] == '\\' && i + 1 < end {
          text.write_char(chars[i])
          i += 1
        }
        text.write_char(chars[i])
      }
      Some((commas, close)) => {
        let alternatives : Array[Array[GlobBracePart]] = []
        let mut from = i + 1
        let bounds = commas.copy()
        bounds.push(close)
        for to in bounds {
          match glob_parse_brace_sequence(chars, from, to, groups, depth + 1) {
            Some(alternative) => alternatives.push(alternative)
            None => return None
          }
          from = to + 1
        }
        if !text.is_empty() {
          parts.push(GlobBraceText(text.to_string()))
          text.reset()
        }
        parts.push(GlobBraceAlt(alternatives))
        i = close
      }
    }
    i += 1
  }
  if !text.is_empty() {
    parts.push(GlobBraceText(text.to_string()))
  }
  Some(parts)
}

///|
// Number of expansions, saturating just above `glob_max_expansions`.
fn glob_count_expansions(sequence : Array[GlobBracePart]) -> Int64 {
  let mut count = 1L
  for part in sequence {
    if part is GlobBraceAlt(alternatives) {
      let mut sum = 0L
      for alternative in alternatives {
        sum += glob_count_expansions(alternative)
      }
      count = count * sum
      if count > glob_max_expansions {
        return glob_max_expansions + 1L
      }
    }
  }
  count
}

///|
fn glob_expand_sequence(sequence : Array[GlobBracePart]) -> Array[String] {
  let mut out : Array[String] = [""]
  for part in sequence {
    match part {
      GlobBraceText(text) => out = out.map(prefix => prefix + text)
      GlobBraceAlt(alternatives) => {
        let expanded : Array[String] = []
        for alternative in alternatives {
          for s in glob_expand_sequence(alternative) {
            expanded.push(s)
          }
        }
        let next : Array[String] = []
        for prefix in out {
          for alternative in expanded {
            next.push(prefix + alternative)
          }
        }
        out = next
      }
    }
  }
  out
}

///|
fn glob_expand_braces(pattern : String) -> Array[String] {
  let chars = pattern.to_array()
  let groups = glob_match_brace_groups(chars)
  if groups.is_empty() {
    return [pattern]
  }
  guard glob_parse_brace_sequence(chars, 0, chars.length(), groups, 0)
    is Some(sequence) else {
    return [pattern]
  }
  let count = glob_count_expansions(sequence)
  if count > glob_max_expansions ||
    count * pattern.length().to_int64() > glob_max_expanded_length {
    [pattern]
  } else {
    glob_expand_sequence(sequence)
  }
}

///|
// `**` also matches zero segments, so its successor is reachable too.
fn glob_closure(nodes : Array[GlobNode], states : Array[Bool]) -> Unit {
  for i in 0..<nodes.length() {
    if states[i] && nodes[i] is GlobNodeGlobstar {
      states[i + 1] = true
    }
  }
}

///|
fn glob_match_token(token : GlobToken, code : Char) -> Bool {
  match token {
    GlobTokChar(c) => c == code
    GlobTokAny => true
    GlobTokStar => false
    GlobTokClass(ranges, negated) => {
      let value = code.to_int()
      let mut found = false
      let mut i = 0
      while i < ranges.length() && !found {
        found = value >= ranges[i] && value <= ranges[i + 1]
        i += 2
      }
      found != negated
    }
  }
}

///|
// Backtracks only to the last `*`, bounding retries by tokens x characters.
fn glob_match_wildcard(
  tokens : Array[GlobToken],
  leading_dot : Bool,
  name : String,
  dot : Bool,
) -> Bool {
  if name == "." ||
    name == ".." ||
    (name.has_prefix(".") && !dot && !leading_dot) {
    return false
  }
  let chars = name.to_array()
  let mut t = 0
  let mut c = 0
  let mut star = -1
  let mut retry_at = 0
  while c < chars.length() {
    if t < tokens.length() && tokens[t] is GlobTokStar {
      star = t
      t += 1
      retry_at = c
      continue
    }
    if t < tokens.length() && glob_match_token(tokens[t], chars[c]) {
      t += 1
      c += 1
    } else if star != -1 {
      t = star + 1
      retry_at += 1
      c = retry_at
    } else {
      return false
    }
  }
  while t < tokens.length() && tokens[t] is GlobTokStar {
    t += 1
  }
  t == tokens.length()
}

///|
fn glob_step(glob : Glob, states : Array[Bool], name : String) -> Array[Bool] {
  let next = Array::make(glob.nodes.length(), false)
  // only a literal segment can name the root of an absolute path
  let root = glob_is_root(name)
  for state in 0..<glob.nodes.length() {
    if !states[state] {
      continue
    }
    match glob.nodes[state] {
      GlobNodeGlobstar =>
        if !root &&
          name != "." &&
          name != ".." &&
          (glob.dot || !name.has_prefix(".")) {
          next[state] = true
        }
      GlobNodeLiteral(value) => if value == name { next[state + 1] = true }
      GlobNodeWildcard(tokens, leading_dot) =>
        if !root && glob_match_wildcard(tokens, leading_dot, name, glob.dot) {
          next[state + 1] = true
        }
      GlobNodeEnd(_) => ()
    }
  }
  glob_closure(glob.nodes, next)
  next
}

///|
/// Compile a glob pattern into a reusable `Glob` (Effect's `Glob.make`).
///
/// Patterns use `/` as the separator. `*` matches any run of characters within
/// one path segment, `?` one character, and `[...]` one character from a set
/// (`!` or `^` negates it; ranges like `a-z` and POSIX classes such as
/// `[[:digit:]]` are allowed). `{a,b}` expands to each alternative and may nest.
/// A segment that is exactly `**` matches zero or more whole segments. A
/// trailing `/` matches only directories (paths ending in `/`), and `\` makes
/// the next character literal.
///
/// Wildcards and `**` skip names starting with `.` unless the pattern segment
/// itself starts with `.` or `dot` is `true`; they never match `.` or `..`. The
/// empty pattern, UNC patterns (`//server/share`) and a `.`/`..` segment after
/// `**` match nothing. Extended globs and a leading `!` are not interpreted.
/// Malformed syntax (an unclosed `[`, braces without a comma) matches literally,
/// as do braces whose expansion would exceed 10,000 alternatives.
#alias(new)
pub fn Glob::make(pattern : StringView, dot~ : Bool = false) -> Glob {
  let pattern = pattern.to_owned()
  let nodes : Array[GlobNode] = []
  let starts : Array[Int32] = []
  for expanded in glob_expand_braces(pattern) {
    let start = nodes.length()
    if glob_compile_pattern(expanded, nodes) {
      starts.push(start)
    }
  }
  let initial = Array::make(nodes.length(), false)
  for start in starts {
    initial[start] = true
  }
  glob_closure(nodes, initial)
  { pattern, dot, nodes, initial, }
}

///|
/// The source text this glob was compiled from.
pub fn Glob::pattern(self : Glob) -> String {
  self.pattern
}

///|
/// Whether wildcards and `**` match names that start with `.`.
pub fn Glob::dot(self : Glob) -> Bool {
  self.dot
}

///|
/// Test whether a `/`-separated path matches this glob (Effect's `Glob.match`;
/// `match` is a MoonBit keyword). Empty segments and `./` segments in the path
/// are ignored. A trailing `/` marks the path as a directory, which a pattern
/// ending in `/` requires. The empty path and UNC paths never match.
pub fn Glob::matches(self : Glob, path : StringView) -> Bool {
  let path = path.to_owned()
  if path == "" || glob_is_unc(path) {
    return false
  }
  let raw : Array[String] = []
  for part in path.split("/") {
    raw.push(part.to_owned())
  }
  let (segments, directory) = glob_normalize(raw)
  let mut states = self.initial
  for name in segments {
    states = glob_step(self, states, name)
    if !states.contains(true) {
      return false
    }
  }
  for state in 0..<self.nodes.length() {
    if states[state] &&
      self.nodes[state] is GlobNodeEnd(directory_only) &&
      (directory || !directory_only) {
      return true
    }
  }
  false
}

///|
/// Return the paths that match this glob, in input order.
pub fn Glob::filter(self : Glob, paths : ArrayView[String]) -> Array[String] {
  let out : Array[String] = []
  for path in paths {
    if self.matches(path) {
      out.push(path)
    }
  }
  out
}

///|
/// Escape glob syntax (`\ * ? [ ] { }`) so that a string matches only itself.
pub fn Glob::escape(input : StringView) -> String {
  let sb = StringBuilder()
  for c in input {
    if c == '\\' ||
      c == '*' ||
      c == '?' ||
      c == '[' ||
      c == ']' ||
      c == '{' ||
      c == '}' {
      sb.write_char('\\')
    }
    sb.write_char(c)
  }
  sb.to_string()
}
