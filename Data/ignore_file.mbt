/// - **Overlay**: builder-values — Effect-v4 `IgnoreFile`: `.gitignore` (wildmatch) and `.dockerignore` (moby patternmatcher / BuildKit) parsers producing `PathFilter`s; pure text parsing, no file system access.

///|
/// The error raised by `PathFilter::dockerignore` for a pattern that Docker
/// rejects or reads as regular expression syntax (Effect `IgnoreFile.ParseError`).
/// `line` is the 1-based line number in the source, counting blank and comment
/// lines, and `pattern` is that line without surrounding whitespace.
#derive(Eq, @debug.Debug)
pub(all) suberror IgnoreFileParseError {
  IgnoreFileParseError(line~ : Int32, pattern~ : String, message~ : String)
}

///|
pub impl Show for IgnoreFileParseError with fn output(self, logger) {
  let IgnoreFileParseError(line~, pattern~, message~) = self
  logger.write_string(
    "IgnoreFileParseError: line \{line}: \{message} (\{pattern})",
  )
}

///|
pub extend IgnoreFileParseError with Show::{output, to_string}

// -----------------------------------------------------------------------------
// gitignore
// -----------------------------------------------------------------------------

///|
// Git's `isspace` classes exclude vertical tab and form feed.
fn ignore_git_class(name : String) -> Array[Int32]? {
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
    "space" => Some([0x09, 0x0a, 0x0d, 0x0d, 0x20, 0x20])
    "upper" => Some([65, 90])
    "xdigit" => Some([48, 57, 65, 70, 97, 102])
    _ => None
  }
}

///|
fn ignore_char_at(chars : Array[Char], i : Int32) -> Char? {
  if i >= 0 && i < chars.length() {
    Some(chars[i])
  } else {
    None
  }
}

///|
// wildmatch's bracket parser: `]` first is a cur, and an unknown class name
// or an unclosed class makes the line match nothing.
fn ignore_parse_git_class(
  chars : Array[Char],
  open : Int32,
) -> (GlobToken, Int32)? {
  let mut i = open + 1
  let negated = ignore_char_at(chars, i) is Some('!' | '^')
  if negated {
    i += 1
  }
  let ranges : Array[Int32] = []
  let mut current = ignore_char_at(chars, i)
  let mut previous : Char? = None
  while true {
    guard current is Some(ch) else { return None }
    let mut cur : Char? = Some(ch)
    if ch == '\\' {
      i += 1
      guard ignore_char_at(chars, i) is Some(escaped) else { return None }
      ranges.push(escaped.to_int())
      ranges.push(escaped.to_int())
      cur = Some(escaped)
    } else if ch == '-' &&
      previous is Some(lo) &&
      ignore_char_at(chars, i + 1) is Some(next) &&
      next != ']' {
      i += 1
      let mut hi = next
      if hi == '\\' {
        i += 1
        guard ignore_char_at(chars, i) is Some(escaped) else { return None }
        hi = escaped
      }
      ranges.push(lo.to_int())
      ranges.push(hi.to_int())
      cur = None
    } else if ch == '[' && ignore_char_at(chars, i + 1) is Some(':') {
      let mut end = i + 2
      while end < chars.length() && chars[end] != ']' {
        end += 1
      }
      if end >= chars.length() {
        return None
      }
      if end == i + 2 || chars[end - 1] != ':' {
        // not a class name, so `[` is a cur
        ranges.push(ch.to_int())
        ranges.push(ch.to_int())
      } else {
        guard ignore_git_class(String::from_array(chars[i + 2:end - 1]))
          is Some(members) else {
          return None
        }
        for code in members {
          ranges.push(code)
        }
        i = end
        cur = None
      }
    } else {
      ranges.push(ch.to_int())
      ranges.push(ch.to_int())
    }
    previous = cur
    i += 1
    current = ignore_char_at(chars, i)
    if current is Some(']') {
      break
    }
  }
  Some((GlobTokClass(ranges, negated), i))
}

///|
// Compiles one segment; `**` inside a segment is a plain `*`.
fn ignore_compile_git_segment(segment : String) -> GlobNode? {
  let chars = segment.to_array()
  let tokens : Array[GlobToken] = []
  let literal = StringBuilder()
  let mut magic = false
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    if ch == '\\' {
      if i + 1 == chars.length() {
        return None
      }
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
    } else if ch == '[' {
      guard ignore_parse_git_class(chars, i) is Some((token, end)) else {
        return None
      }
      magic = true
      tokens.push(token)
      i = end
    } else {
      literal.write_char(ch)
      tokens.push(GlobTokChar(ch))
    }
    i += 1
  }
  if magic {
    Some(GlobNodeWildcard(tokens, tokens[0] is GlobTokChar('.')))
  } else {
    Some(GlobNodeLiteral(literal.to_string()))
  }
}

///|
// git's `trim_trailing_spaces`: unescaped trailing spaces only.
fn ignore_trim_trailing_spaces(line : Array[Char]) -> Array[Char] {
  let mut space = -1
  let mut i = 0
  while i < line.length() {
    if line[i] == ' ' {
      if space == -1 {
        space = i
      }
    } else if line[i] == '\\' {
      i += 1
      if i == line.length() {
        return line
      }
      space = -1
    } else {
      space = -1
    }
    i += 1
  }
  if space == -1 {
    line
  } else {
    line[:space].to_owned()
  }
}

///|
// wildmatch reads an escaped `\/` as a separator too.
fn ignore_split_git_segments(pattern : Array[Char]) -> Array[String] {
  let segments : Array[String] = []
  let mut start = 0
  for i, ch in pattern {
    if ch == '/' {
      segments.push(String::from_array(pattern[start:i]))
      start = i + 1
    }
  }
  segments.push(String::from_array(pattern[start:]))
  for i in 0..<(segments.length() - 1) {
    let segment = segments[i].to_array()
    let mut escapes = 0
    while escapes < segment.length() &&
          segment[segment.length() - 1 - escapes] == '\\' {
      escapes += 1
    }
    if escapes % 2 == 1 {
      segments[i] = String::from_array(segment[:segment.length() - 1])
    }
  }
  segments
}

///|
priv struct IgnoreGitRule {
  negated : Bool
  directory_only : Bool
  nodes : Array[GlobNode]
}

///|
fn ignore_parse_git_rule(line : String) -> IgnoreGitRule? {
  let mut pattern = ignore_trim_trailing_spaces(line.to_array())
  let negated = pattern.length() > 0 && pattern[0] == '!'
  if negated {
    pattern = pattern[1:].to_owned()
  }
  let directory_only = pattern.length() > 0 &&
    pattern[pattern.length() - 1] == '/'
  if directory_only {
    pattern = pattern[:pattern.length() - 1].to_owned()
  }
  if pattern.is_empty() {
    return None
  }
  let nodes : Array[GlobNode] = []
  if !pattern.contains('/') {
    // matches the basename at any depth below the scope
    guard ignore_compile_git_segment(String::from_array(pattern))
      is Some(segment) else {
      return None
    }
    nodes.push(GlobNodeGlobstar)
    nodes.push(segment)
    nodes.push(GlobNodeEnd(false))
    return Some({ negated, directory_only, nodes, })
  }
  let anchored = if pattern[0] == '/' {
    pattern[1:].to_owned()
  } else {
    pattern
  }
  let segments = ignore_split_git_segments(anchored)
  for i, segment in segments {
    if segment == "" || segment == "." {
      return None
    }
    if segment == "**" {
      if i == segments.length() - 1 {
        // a trailing `/**` matches everything inside, not the directory itself
        nodes.push(GlobNodeWildcard([GlobTokStar], false))
        nodes.push(GlobNodeGlobstar)
      } else if !(nodes.last() is Some(GlobNodeGlobstar)) {
        nodes.push(GlobNodeGlobstar)
      }
      continue
    }
    guard ignore_compile_git_segment(segment) is Some(node) else { return None }
    nodes.push(node)
  }
  // the rule, not the automaton, restricts a trailing `/` to directories
  nodes.push(GlobNodeEnd(false))
  Some({ negated, directory_only, nodes, })
}

///|
fn ignore_lines(source : StringView) -> Array[String] {
  let lines : Array[String] = []
  for part in source.split("\n") {
    let line = part.to_owned()
    lines.push(
      if line.has_suffix("\r") {
        line[:line.length() - 1].to_owned()
      } else {
        line
      },
    )
  }
  lines
}

///|
fn ignore_strip_bom(text : String) -> String {
  if text.has_prefix("\u{FEFF}") {
    text[1:].to_owned()
  } else {
    text
  }
}

///|
/// Parse the contents of a `.gitignore` file into a `PathFilter` (Effect
/// `IgnoreFile.gitignore`).
///
/// `scope` is the `/`-separated directory, relative to the root, that contains
/// the file (default: the root). Lines only apply to paths strictly below it, and
/// its segments are matched literally. Lines are read as Git reads them: blank
/// lines and lines starting with `#` are skipped, `\#` and `\!` escape a
/// leading `#` or `!`, and trailing spaces are dropped unless escaped with a backslash.
/// A line with a `/` other than a trailing one is anchored to the scope;
/// otherwise it matches a name at any depth. A trailing `/` matches only
/// directories. Only `**/`, `/**` and `/**/` are special; any other `**` is
/// a plain `*`. Malformed lines, such as an unclosed `[` or a trailing backslash,
/// match nothing and produce no rule.
///
/// Each other line becomes one rule, in order: an exclusion with a `Barrier`
/// subtree, or for a `!` line an inclusion with a `SelfOnly` subtree, so an
/// exception cannot re-include a path inside an excluded directory. Matching is
/// case-sensitive and by Unicode code point. Combine several files with
/// `PathFilter::concat` from lowest to highest precedence. Raises `InvalidScope`
/// for a scope with an empty, `.` or `..` segment, even without rules.
pub fn PathFilter::gitignore(
  source : StringView,
  scope~ : StringView = "",
) -> PathFilter raise PathFilterError {
  ignore(path_filter_split_scope(scope))
  let rules : Array[PathFilterRule] = []
  for line in ignore_lines(ignore_strip_bom(source.to_owned())) {
    if line == "" || line.has_prefix("#") {
      continue
    }
    guard ignore_parse_git_rule(line) is Some(rule) else { continue }
    let initial = Array::make(rule.nodes.length(), false)
    initial[0] = true
    glob_closure(rule.nodes, initial)
    let glob : Glob = { pattern: line, dot: true, nodes: rule.nodes, initial, }
    let matcher = PathMatcher::from_compiled(glob)
    if rule.negated {
      rules.push(
        PathFilterRule::include_matcher(
          matcher,
          directory_only=rule.directory_only,
          scope~,
          subtree=SelfOnly,
        ),
      )
    } else {
      rules.push(
        PathFilterRule::exclude_matcher(
          matcher,
          directory_only=rule.directory_only,
          scope~,
          subtree=Barrier,
        ),
      )
    }
  }
  path_filter_new(rules, false, [])
}

// -----------------------------------------------------------------------------
// dockerignore
// -----------------------------------------------------------------------------

///|
priv enum DockerToken {
  DockerChar(Int32)
  DockerAny
  DockerClass(Array[Int32], Bool)
  // zero or more code points other than `/`
  DockerStar
  // zero or more code points other than LF, Go's `.*`
  DockerStarAll
  // starts the optional `(.*/)?` group, whose body is the next token
  DockerGroupStart
  DockerGroupBody
}

///|
// Go's `unicode.IsSpace`, which unlike a plain trim excludes U+FEFF.
fn ignore_is_go_space(code : Int32) -> Bool {
  (code >= 0x09 && code <= 0x0d) ||
  code == 0x20 ||
  code == 0x85 ||
  code == 0xa0 ||
  code == 0x1680 ||
  (code >= 0x2000 && code <= 0x200a) ||
  code == 0x2028 ||
  code == 0x2029 ||
  code == 0x202f ||
  code == 0x205f ||
  code == 0x3000
}

///|
// Go's `strings.TrimSpace`.
fn ignore_go_trim(value : String) -> String {
  let chars = value.to_array()
  let mut start = 0
  let mut end = chars.length()
  while start < end && ignore_is_go_space(chars[start].to_int()) {
    start += 1
  }
  while end > start && ignore_is_go_space(chars[end - 1].to_int()) {
    end -= 1
  }
  String::from_array(chars[start:end])
}

///|
// Go's `path.Clean`.
fn ignore_go_clean(path : String) -> String {
  if path == "" {
    return "."
  }
  let rooted = path.has_prefix("/")
  let out : Array[String] = []
  for part in path.split("/") {
    let segment = part.to_owned()
    if segment == "" || segment == "." {
      continue
    }
    if segment == ".." {
      if out.length() > 0 && out[out.length() - 1] != ".." {
        ignore(out.pop())
      } else if !rooted {
        out.push("..")
      }
      continue
    }
    out.push(segment)
  }
  let joined = out.join("/")
  if rooted {
    "/" + joined
  } else if joined == "" {
    "."
  } else {
    joined
  }
}

///|
priv enum GoChunkResult {
  GoRest(Int32)
  GoMismatch
  GoBadSyntax
}

///|
// An escaped class cur followed by more of the chunk: (code, end).
fn ignore_go_member(chunk : Array[Char], at : Int32) -> (Int32, Int32)? {
  let mut at = at
  if at >= chunk.length() || chunk[at] == '-' || chunk[at] == ']' {
    return None
  }
  if chunk[at] == '\\' {
    at += 1
    if at >= chunk.length() {
      return None
    }
  }
  if at + 1 < chunk.length() {
    Some((chunk[at].to_int(), at + 1))
  } else {
    None
  }
}

///|
fn ignore_go_match_chunk(
  chunk : Array[Char],
  name : Array[Char],
) -> GoChunkResult {
  let mut failed = false
  let mut k = 0
  let mut c = 0
  while c < chunk.length() {
    failed = failed || k == name.length()
    let ch = chunk[c]
    if ch == '[' {
      let code = if failed {
        -1
      } else {
        let v = name[k].to_int()
        k += 1
        v
      }
      c += 1
      let negated = c < chunk.length() && chunk[c] == '^'
      if negated {
        c += 1
      }
      let mut matched = false
      let mut ranges = 0
      while !(c < chunk.length() && chunk[c] == ']' && ranges > 0) {
        guard ignore_go_member(chunk, c) is Some((lo, lo_end)) else {
          return GoBadSyntax
        }
        let mut hi = lo
        let mut hi_end = lo_end
        if lo_end < chunk.length() && chunk[lo_end] == '-' {
          guard ignore_go_member(chunk, lo_end + 1) is Some((h, h_end)) else {
            return GoBadSyntax
          }
          hi = h
          hi_end = h_end
        }
        matched = matched || (lo <= code && code <= hi)
        c = hi_end
        ranges += 1
      }
      c += 1
      failed = failed || matched == negated
    } else if ch == '?' {
      if !failed {
        failed = name[k] == '/'
        k += 1
      }
      c += 1
    } else {
      if ch == '\\' {
        c += 1
        if c == chunk.length() {
          return GoBadSyntax
        }
      }
      if !failed {
        failed = chunk[c] != name[k]
        k += 1
      }
      c += 1
    }
  }
  if failed {
    GoMismatch
  } else {
    GoRest(k)
  }
}

///|
// Port of Go's `filepath.Match(pattern, ".")`, which `PatternMatcher` uses to
// reject bad syntax. Only chunks reached before a mismatch are checked.
fn ignore_is_go_match_syntax(pattern : Array[Char]) -> Bool {
  let mut name : Array[Char] = ['.']
  let mut p = 0
  while p < pattern.length() {
    let mut star = false
    while p < pattern.length() && pattern[p] == '*' {
      p += 1
      star = true
    }
    let mut end = p
    let mut in_range = false
    while end < pattern.length() {
      let ch = pattern[end]
      if ch == '\\' {
        if end + 1 < pattern.length() {
          end += 1
        }
      } else if ch == '[' {
        in_range = true
      } else if ch == ']' {
        in_range = false
      } else if ch == '*' && !in_range {
        break
      }
      end += 1
    }
    let chunk = pattern[p:end].to_owned()
    p = end
    if star && chunk.is_empty() {
      return true
    }
    let rest = ignore_go_match_chunk(chunk, name)
    if rest is GoRest(r) && (r == name.length() || p < pattern.length()) {
      name = name[r:].to_owned()
      continue
    }
    if rest is GoBadSyntax {
      return false
    }
    let mut advanced = false
    if star {
      let mut i = 0
      while i < name.length() && name[i] != '/' {
        let skipped = name[i + 1:].to_owned()
        match ignore_go_match_chunk(chunk, skipped) {
          GoBadSyntax => return false
          GoRest(n) if !(p == pattern.length() && n < skipped.length()) => {
            name = skipped[n:].to_owned()
            advanced = true
            break
          }
          _ => ()
        }
        i += 1
      }
    }
    if !advanced {
      return true
    }
  }
  true
}

///|
fn ignore_re2_class(name : String) -> Array[Int32]? {
  match name {
    "ascii" => Some([0x00, 0x7f])
    "space" => Some([0x09, 0x0d, 0x20, 0x20])
    "word" => Some([48, 57, 65, 90, 0x5f, 0x5f, 97, 122])
    "xdigit" => Some([48, 57, 65, 70, 97, 102])
    "alnum"
    | "alpha"
    | "blank"
    | "cntrl"
    | "digit"
    | "graph"
    | "lower"
    | "print"
    | "punct"
    | "upper" => ignore_git_class(name)
    _ => None
  }
}

///|
let ignore_re2_class_names = "alnum, alpha, ascii, blank, cntrl, digit, graph, lower, print, punct, space, upper, word, xdigit"

///|
// Sorted, non-overlapping ranges, as the POSIX tables are.
fn ignore_complement(ranges : Array[Int32]) -> Array[Int32] {
  let out : Array[Int32] = []
  let mut next = 0
  let mut i = 0
  while i < ranges.length() {
    if ranges[i] > next {
      out.push(next)
      out.push(ranges[i] - 1)
    }
    next = ranges[i + 1] + 1
    i += 2
  }
  if next <= 0x10ffff {
    out.push(next)
    out.push(0x10ffff)
  }
  out
}

///|
// A backslash before a letter or digit is Go regexp syntax (`\d`), and Go
// rejects one before a non-ASCII character, so neither is an escaped literal.
fn ignore_escape_error(ch : Char) -> String? {
  if (ch >= 'a' && ch <= 'z') ||
    (ch >= 'A' && ch <= 'Z') ||
    (ch >= '0' && ch <= '9') {
    Some(
      "\"\\\{ch}\" is regular expression syntax in Docker, not an escaped \"\{ch}\"; write \"\{ch}\" without the backslash to match it literally",
    )
  } else if ch.to_int() >= 0x80 {
    Some(
      "\"\\\{ch}\" is not a valid escape in Docker; write \"\{ch}\" without the backslash to match it literally",
    )
  } else {
    None
  }
}

///|
// One class cur: (code, end) or an error.
fn ignore_docker_member(
  chars : Array[Char],
  i : Int32,
) -> Result[(Int32, Int32), String] {
  let ch = chars[i]
  if ch == '*' || ch == '?' {
    return Err(
      "\"\{ch}\" inside a bracket class is regular expression syntax in Docker; escape it as \"\\\{ch}\" to match it literally",
    )
  }
  if ch != '\\' {
    return Ok((ch.to_int(), i + 1))
  }
  guard ignore_char_at(chars, i + 1) is Some(next) else {
    return Err("missing closing ]")
  }
  match ignore_escape_error(next) {
    Some(message) => Err(message)
    None => Ok((next.to_int(), i + 2))
  }
}

///|
// One bracket class as Go's regexp parser reads the generated expression.
fn ignore_parse_docker_class(
  chars : Array[Char],
  open : Int32,
) -> Result[(DockerToken, Int32), String] {
  let mut i = open + 1
  let negated = ignore_char_at(chars, i) is Some('^')
  if negated {
    i += 1
  }
  let ranges : Array[Int32] = []
  let mut first = true
  while true {
    guard ignore_char_at(chars, i) is Some(ch) else {
      return Err("missing closing ]")
    }
    if ch == ']' && !first {
      return Ok((DockerClass(ranges, negated), i))
    }
    first = false
    if ch == '[' && ignore_char_at(chars, i + 1) is Some(':') {
      let mut close = -1
      let mut j = i + 2
      while j + 1 < chars.length() {
        if chars[j] == ':' && chars[j + 1] == ']' {
          close = j
          break
        }
        j += 1
      }
      if close != -1 {
        let name = String::from_array(chars[i + 2:close])
        let negated_class = name.has_prefix("^")
        let bare = if negated_class { name[1:].to_owned() } else { name }
        guard ignore_re2_class(bare) is Some(members) else {
          return Err(
            "unknown character class \"[:\{name}:]\"; the supported names are \{ignore_re2_class_names}",
          )
        }
        for
          code in (if negated_class {
            ignore_complement(members)
          } else {
            members
          }) {
          ranges.push(code)
        }
        i = close + 2
        continue
      }
    }
    let (lo, lo_end) = match ignore_docker_member(chars, i) {
      Ok(v) => v
      Err(message) => return Err(message)
    }
    i = lo_end
    let mut hi = lo
    if ignore_char_at(chars, i) is Some('-') &&
      ignore_char_at(chars, i + 1) is Some(next) &&
      next != ']' {
      i += 1
      let (h, h_end) = match ignore_docker_member(chars, i) {
        Ok(v) => v
        Err(message) => return Err(message)
      }
      if h < lo {
        return Err("invalid character class range")
      }
      i = h_end
      hi = h
    }
    ranges.push(lo)
    ranges.push(hi)
  }
  Err("missing closing ]")
}

///|
fn ignore_docker_class_matches(
  ranges : Array[Int32],
  negated : Bool,
  code : Int32,
) -> Bool {
  let mut found = false
  let mut i = 0
  while i < ranges.length() && !found {
    found = code >= ranges[i] && code <= ranges[i + 1]
    i += 2
  }
  found != negated
}

///|
// Thompson simulation over code points: one match costs path length x token
// count.
fn ignore_docker_match_tokens(
  tokens : Array[DockerToken],
  path : String,
) -> Bool {
  let end = tokens.length()
  let seen = Array::make(end + 1, 0)
  let mut generation = 1
  let mut current : Array[Int32] = []
  let mut next : Array[Int32] = []
  let stack : Array[Int32] = []
  let add = (list : Array[Int32], start : Int32) => {
    stack.push(start)
    while stack.pop() is Some(state) {
      if seen[state] == generation {
        continue
      }
      seen[state] = generation
      list.push(state)
      if state < end {
        match tokens[state] {
          DockerStar | DockerStarAll => stack.push(state + 1)
          DockerGroupStart => {
            stack.push(state + 2)
            stack.push(state + 1)
          }
          _ => ()
        }
      }
    }
  }
  add(current, 0)
  for ch in path {
    let code = ch.to_int()
    generation += 1
    next.clear()
    for state in current {
      if state >= end {
        continue
      }
      match tokens[state] {
        DockerChar(c) => if c == code { add(next, state + 1) }
        DockerAny => if code != 0x2f { add(next, state + 1) }
        DockerClass(ranges, negated) =>
          if ignore_docker_class_matches(ranges, negated, code) {
            add(next, state + 1)
          }
        DockerStar => if code != 0x2f { add(next, state) }
        DockerStarAll => if code != 0x0a { add(next, state) }
        DockerGroupBody => {
          if code != 0x0a {
            add(next, state)
          }
          if code == 0x2f {
            add(next, state + 1)
          }
        }
        DockerGroupStart => ()
      }
    }
    if next.is_empty() {
      return false
    }
    let swap = current
    current = next
    next = swap
  }
  seen[end] == generation
}

///|
priv enum DockerKind {
  DockerExact
  DockerPrefix
  DockerSuffix
  DockerTokens
}

///|
// `Pattern.compile` from moby/patternmatcher, with the generated regular
// expression replaced by tokens and the reference's string fast paths kept.
fn ignore_compile_docker(pattern : String) -> Result[(String) -> Bool, String] {
  let chars = pattern.to_array()
  if !ignore_is_go_match_syntax(chars) {
    return Err("syntax error in pattern")
  }
  let mut kind = DockerExact
  let tokens : Array[DockerToken] = []
  // `text/scanner` skips a leading BOM; the string fast paths keep it
  let mut i = if chars.length() > 0 && chars[0] == '\u{FEFF}' { 1 } else { 0 }
  let mut iteration = 0
  while i < chars.length() {
    let ch = chars[i]
    i += 1
    if ch == '*' {
      if ignore_char_at(chars, i) is Some('*') {
        i += 1
        if ignore_char_at(chars, i) is Some('/') {
          i += 1
        }
        if i == chars.length() {
          if kind is DockerExact {
            kind = DockerPrefix
          } else {
            tokens.push(DockerStarAll)
            kind = DockerTokens
          }
        } else {
          tokens.push(DockerGroupStart)
          tokens.push(DockerGroupBody)
          kind = DockerTokens
        }
        if iteration == 0 {
          kind = DockerSuffix
        }
      } else {
        tokens.push(DockerStar)
        kind = DockerTokens
      }
    } else if ch == '?' {
      tokens.push(DockerAny)
      kind = DockerTokens
    } else if ch == '\\' {
      guard ignore_char_at(chars, i) is Some(next) else {
        return Err(
          "a trailing backslash is regular expression syntax in Docker; escape it as \"\\\\\" to match a literal backslash",
        )
      }
      i += 1
      if ignore_escape_error(next) is Some(message) {
        return Err(message)
      }
      tokens.push(DockerChar(next.to_int()))
      kind = DockerTokens
    } else if ch == '[' {
      match ignore_parse_docker_class(chars, i - 1) {
        Ok((token, end)) => {
          tokens.push(token)
          i = end + 1
        }
        Err(message) => return Err(message)
      }
      kind = DockerTokens
    } else if ch == ']' {
      tokens.push(DockerChar(ch.to_int()))
      kind = DockerTokens
    } else if ch == '^' {
      return Err(
        "\"^\" outside a bracket class is regular expression syntax in Docker; escape it as \"\\^\" to match it literally",
      )
    } else {
      tokens.push(DockerChar(ch.to_int()))
    }
    iteration += 1
  }
  match kind {
    DockerExact => Ok(path => path == pattern)
    DockerPrefix => {
      let prefix = pattern[:pattern.length() - 2].to_owned()
      Ok(path => path.has_prefix(prefix))
    }
    DockerSuffix => {
      // `**/foo` also matches `foo`
      let suffix = pattern[2:].to_owned()
      Ok(path => {
        path.has_suffix(suffix) ||
        (suffix.has_prefix("/") && path == suffix[1:].to_owned())
      })
    }
    DockerTokens => Ok(path => ignore_docker_match_tokens(tokens, path))
  }
}

///|
// fsutil's `patternWithoutTrailingGlob`, stripping only one trailing glob.
fn ignore_without_trailing_glob(pattern : String) -> String {
  if pattern.has_suffix("/**") {
    pattern[:pattern.length() - 3].to_owned()
  } else if pattern.has_suffix("/*") {
    pattern[:pattern.length() - 2].to_owned()
  } else {
    pattern
  }
}

///|
// BuildKit's wildcard-free prefix rule. Docker's `**` crosses `/`, so a
// stripped `/**` also matches everything below the prefix. Docker ignores
// whether a path is a directory.
fn ignore_docker_matcher(
  pattern : String,
  matches : (String) -> Bool,
) -> PathMatcher {
  let prefix = ignore_without_trailing_glob(pattern)
  let everything = pattern.has_suffix("/**")
  let mut wildcard = false
  for ch in prefix {
    if ch is ('*' | '[' | ']' | '?' | '^' | '\\') {
      wildcard = true
    }
  }
  let below : ((String) -> Bool)? = if wildcard {
    None
  } else {
    Some(directory => {
      directory == "" ||
      (prefix + "/").has_prefix(directory + "/") ||
      (everything && directory.has_prefix(prefix + "/"))
    })
  }
  {
    match_fn: (path, _) => matches(path),
    below_fn: below,
    glob: None,
    directory_sensitive: false,
  }
}

///|
/// Parse the contents of a `.dockerignore` file into a `PathFilter` (Effect
/// `IgnoreFile.dockerignore`).
///
/// Lines are read as Docker reads them: a line starting with `#` is a comment,
/// surrounding whitespace is trimmed, and each pattern is cleaned, so `./a`,
/// `/a` and `a/` all mean `a`. `**` matches any number of characters
/// including `/` wherever it appears. Each other line becomes one rule with an
/// `Inherit` subtree, in order: an exclusion, or for a `!` line an inclusion. A
/// pattern matching a directory also applies to every path inside it, but only
/// if it changes the directory's result at that point in the file: in `d`,
/// `!d/keep`, `d` the third line does not, so `d/keep` is kept.
///
/// Raises `IgnoreFileParseError` where Docker rejects the file (a lone `!`, an
/// unclosed `[`) or would read a pattern as regular expression syntax: `*` or
/// `?` inside a bracket class, a trailing backslash, `^` outside a class, a
/// backslash before a letter, digit or non-ASCII character, and unknown
/// character class names.
pub fn PathFilter::dockerignore(
  source : StringView,
) -> PathFilter raise IgnoreFileParseError {
  let rules : Array[PathFilterRule] = []
  for index, raw in ignore_lines(source) {
    let line = if index == 0 { ignore_strip_bom(raw) } else { raw }
    if line.has_prefix("#") {
      continue
    }
    let trimmed = ignore_go_trim(line)
    if trimmed == "" {
      continue
    }
    let mut exclusion = trimmed.has_prefix("!")
    let mut pattern = if exclusion {
      ignore_go_trim(trimmed[1:].to_owned())
    } else {
      trimmed
    }
    if pattern != "" {
      pattern = ignore_go_clean(pattern)
      if pattern.length() > 1 && pattern.has_prefix("/") {
        pattern = pattern[1:].to_owned()
      }
    }
    if exclusion {
      pattern = "!" + pattern
    }
    // `New` trims and cleans the result again before reading a leading `!`,
    // so `!/` is a bare `!`, `/ x` is `x` and `/!x` is an exception
    pattern = ignore_go_trim(pattern)
    if pattern == "" {
      continue
    }
    pattern = ignore_go_clean(pattern)
    exclusion = pattern.has_prefix("!")
    if exclusion {
      if pattern.length() == 1 {
        raise IgnoreFileParseError(
          line=index + 1,
          pattern=trimmed,
          message="illegal exclusion pattern: \"!\"",
        )
      }
      pattern = pattern[1:].to_owned()
    }
    let matches = match ignore_compile_docker(pattern) {
      Ok(f) => f
      Err(message) =>
        raise IgnoreFileParseError(line=index + 1, pattern=trimmed, message~)
    }
    let matcher = ignore_docker_matcher(pattern, matches)
    rules.push({
      including: exclusion,
      matcher,
      directory_only: false,
      scope: [],
      subtree: Inherit,
    })
  }
  path_filter_new(rules, false, [])
}
