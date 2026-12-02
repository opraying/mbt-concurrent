/// - **Overlay**: builder-values — Configurable mutable HTTP path router matching Effect FindMyWay.

///|
/// Error raised when registering an invalid or colliding route in FindMyWay.
#derive(Eq, @debug.Debug)
pub(all) suberror FindMyWayError {
  /// Two routes share the same HTTP method and normalized pattern.
  DuplicateRoute(String)
  /// A route pattern is syntactically invalid (e.g. non-terminal optional param or invalid regex).
  InvalidRoute(String)
}

///|
/// Configuration for FindMyWay path matching (Effect FindMyWay.RouterConfig).
#derive(Eq, @debug.Debug)
pub(all) struct RouterConfig {
  /// Treats `/a/` and `/a` as identical when true.
  ignore_trailing_slash : Bool
  /// Collapses repeated `/` characters when true.
  ignore_duplicate_slashes : Bool
  /// Preserves letter case when matching static route segments.
  case_sensitive : Bool
  /// Maximum decoded length of a path parameter.
  max_param_length : Int32
  /// Treats `;` as starting the query string when true.
  use_semicolon_delimiter : Bool
  /// Percent-decodes static segments before matching when true.
  decode_static_path : Bool
}

///|
/// Result of a successful FindMyWay route lookup (Effect FindMyWay.FindResult).
pub(all) struct FindResult[A] {
  /// Matched route handler.
  handler : A
  /// Extracted path parameters.
  params : Map[String, String]
  /// Parsed query string parameters.
  search_params : UrlParams
}

///|
priv enum CharClassItem {
  CRange(Char, Char)
  CDigit
  CNonDigit
  CWord
  CNonWord
  CSpace
  CNonSpace
}

///|
priv enum RegexNode {
  REmpty
  RLit(Char)
  RAny
  RClass(Bool, Array[CharClassItem])
  RSeq(Array[RegexNode])
  RAlt(Array[RegexNode])
  RRepeat(RegexNode, Int32, Int32?, Bool)
  RLookahead(Bool, RegexNode)
  RStart
  REnd
}

///|
priv enum SegPart {
  Lit(String)
  PlainParam(String)
  RegexParam(String, RegexNode)
}

///|
priv enum PathSegment {
  Static(String)
  Complex(Array[SegPart], String, String)
  Param(String)
  Wildcard(String)
}

///|
priv struct FindMyWayEntry[A] {
  http_method : HttpMethod?
  canonical_pattern : String
  segments : Array[PathSegment]
  handler : A
}

///|
/// Configurable mutable HTTP path router (Effect FindMyWay).
pub struct FindMyWay[A] {
  priv config : RouterConfig
  priv entries : Array[FindMyWayEntry[A]]
}

///|
/// Default lenient router configuration.
pub fn FindMyWay::default_config() -> RouterConfig {
  {
    ignore_trailing_slash: true,
    ignore_duplicate_slashes: true,
    case_sensitive: false,
    max_param_length: 100,
    use_semicolon_delimiter: true,
    decode_static_path: true,
  }
}

///|
/// Strict router configuration that disables path normalization and matches
/// static route text literally (Effect FindMyWay.strictConfig).
pub fn FindMyWay::strict_config() -> RouterConfig {
  {
    ignore_trailing_slash: false,
    ignore_duplicate_slashes: false,
    case_sensitive: true,
    max_param_length: 100,
    use_semicolon_delimiter: false,
    decode_static_path: false,
  }
}

///|
/// Create an empty mutable FindMyWay router (Effect FindMyWay.make).
pub fn[A] FindMyWay::make(config? : RouterConfig) -> FindMyWay[A] {
  { config: config.unwrap_or(FindMyWay::default_config()), entries: [], }
}

///|
fn is_regex_word_char(c : Char) -> Bool {
  is_alnum(c) || c == '_'
}

///|
fn is_regex_space_char(c : Char) -> Bool {
  c == ' ' ||
  c == '\t' ||
  c == '\n' ||
  c == '\r' ||
  c == '\u000b' ||
  c == '\u000c'
}

///|
fn match_char_class_item(item : CharClassItem, c : Char) -> Bool {
  match item {
    CRange(lo, hi) => c.to_int() >= lo.to_int() && c.to_int() <= hi.to_int()
    CDigit => c.is_ascii_digit()
    CNonDigit => !c.is_ascii_digit()
    CWord => is_regex_word_char(c)
    CNonWord => !is_regex_word_char(c)
    CSpace => is_regex_space_char(c)
    CNonSpace => !is_regex_space_char(c)
  }
}

///|
priv struct RegexParser {
  chars : Array[Char]
  mut pos : Int32
}

///|
fn RegexParser::peek(self : RegexParser) -> Char? {
  if self.pos < self.chars.length() {
    Some(self.chars[self.pos])
  } else {
    None
  }
}

///|
fn RegexParser::next(self : RegexParser) -> Char? {
  if self.pos < self.chars.length() {
    let c = self.chars[self.pos]
    self.pos = self.pos + 1
    Some(c)
  } else {
    None
  }
}

///|
fn RegexParser::parse_escape_atom(
  self : RegexParser,
) -> RegexNode raise FindMyWayError {
  guard self.next() is Some(c) else {
    raise InvalidRoute("trailing backslash in route regex")
  }
  match c {
    'd' => RClass(false, [CDigit])
    'D' => RClass(false, [CNonDigit])
    'w' => RClass(false, [CWord])
    'W' => RClass(false, [CNonWord])
    's' => RClass(false, [CSpace])
    'S' => RClass(false, [CNonSpace])
    't' => RLit('\t')
    'n' => RLit('\n')
    'r' => RLit('\r')
    'x' => {
      if self.pos + 1 >= self.chars.length() {
        raise InvalidRoute("invalid \\x escape in route regex")
      }
      match
        (hex_value(self.chars[self.pos]), hex_value(self.chars[self.pos + 1])) {
        (Some(h), Some(l)) => {
          self.pos = self.pos + 2
          RLit((h * 16 + l).unsafe_to_char())
        }
        _ => raise InvalidRoute("invalid \\x escape in route regex")
      }
    }
    other => RLit(other)
  }
}

///|
fn RegexParser::parse_class_escape(
  self : RegexParser,
) -> CharClassItem raise FindMyWayError {
  guard self.next() is Some(c) else {
    raise InvalidRoute("trailing backslash in character class")
  }
  match c {
    'd' => CDigit
    'D' => CNonDigit
    'w' => CWord
    'W' => CNonWord
    's' => CSpace
    'S' => CNonSpace
    't' => CRange('\t', '\t')
    'n' => CRange('\n', '\n')
    'r' => CRange('\r', '\r')
    other => CRange(other, other)
  }
}

///|
fn RegexParser::parse_char_class(
  self : RegexParser,
) -> RegexNode raise FindMyWayError {
  let negated = if self.peek() == Some('^') {
    ignore(self.next())
    true
  } else {
    false
  }
  let items : Array[CharClassItem] = []
  let mut first = true
  while true {
    guard self.peek() is Some(c) else {
      raise InvalidRoute("unterminated character class in route regex")
    }
    if c == ']' && !first {
      ignore(self.next())
      break
    }
    first = false
    if c == '\\' {
      ignore(self.next())
      let item = self.parse_class_escape()
      match item {
        CRange(lo, _) if self.peek() == Some('-') &&
          self.pos + 1 < self.chars.length() &&
          self.chars[self.pos + 1] != ']' => {
          ignore(self.next()) // '-'
          let hi = if self.peek() == Some('\\') {
            ignore(self.next())
            match self.parse_class_escape() {
              CRange(h, _) => h
              _ => raise InvalidRoute("invalid range end in character class")
            }
          } else {
            self.next().unwrap()
          }
          items.push(CRange(lo, hi))
        }
        _ => items.push(item)
      }
    } else {
      let lo = self.next().unwrap()
      if self.peek() == Some('-') &&
        self.pos + 1 < self.chars.length() &&
        self.chars[self.pos + 1] != ']' {
        ignore(self.next()) // '-'
        let hi = if self.peek() == Some('\\') {
          ignore(self.next())
          match self.parse_class_escape() {
            CRange(h, _) => h
            _ => raise InvalidRoute("invalid range end in character class")
          }
        } else {
          self.next().unwrap()
        }
        items.push(CRange(lo, hi))
      } else {
        items.push(CRange(lo, lo))
      }
    }
  }
  RClass(negated, items)
}

///|
fn RegexParser::parse_quantifier_brace(self : RegexParser) -> (Int32, Int32?)? {
  let saved = self.pos
  if self.peek() != Some('{') {
    return None
  }
  ignore(self.next())
  let mut min_val = 0
  let mut has_min = false
  while self.peek() is Some(c) && c.is_ascii_digit() {
    has_min = true
    if min_val > 10000 {
      self.pos = saved
      return None
    }
    min_val = min_val * 10 + (c.to_int() - 48)
    ignore(self.next())
  }
  if !has_min || min_val > 10000 {
    self.pos = saved
    return None
  }
  match self.peek() {
    Some('}') => {
      ignore(self.next())
      Some((min_val, Some(min_val)))
    }
    Some(',') => {
      ignore(self.next())
      if self.peek() == Some('}') {
        ignore(self.next())
        return Some((min_val, None))
      }
      let mut max_val = 0
      let mut has_max = false
      while self.peek() is Some(c) && c.is_ascii_digit() {
        has_max = true
        if max_val > 10000 {
          self.pos = saved
          return None
        }
        max_val = max_val * 10 + (c.to_int() - 48)
        ignore(self.next())
      }
      if has_max &&
        max_val <= 10000 &&
        max_val >= min_val &&
        self.peek() == Some('}') {
        ignore(self.next())
        Some((min_val, Some(max_val)))
      } else {
        self.pos = saved
        None
      }
    }
    _ => {
      self.pos = saved
      None
    }
  }
}

///|
fn RegexParser::parse_atom(
  self : RegexParser,
) -> RegexNode? raise FindMyWayError {
  match self.peek() {
    None | Some(')') | Some('|') => None
    Some('^') => {
      ignore(self.next())
      Some(RStart)
    }
    Some('$') => {
      ignore(self.next())
      Some(REnd)
    }
    Some('.') => {
      ignore(self.next())
      Some(RAny)
    }
    Some('\\') => {
      ignore(self.next())
      Some(self.parse_escape_atom())
    }
    Some('[') => {
      ignore(self.next())
      Some(self.parse_char_class())
    }
    Some('(') => {
      ignore(self.next())
      let mut lookahead : Bool? = None
      if self.peek() == Some('?') && self.pos + 1 < self.chars.length() {
        let next_c = self.chars[self.pos + 1]
        if next_c == ':' {
          self.pos = self.pos + 2
        } else if next_c == '=' {
          self.pos = self.pos + 2
          lookahead = Some(true)
        } else if next_c == '!' {
          self.pos = self.pos + 2
          lookahead = Some(false)
        }
      }
      let inner = self.parse_alt()
      guard self.next() == Some(')') else {
        raise InvalidRoute("unclosed group in route regex")
      }
      match lookahead {
        Some(pos_flag) => Some(RLookahead(pos_flag, inner))
        None => Some(inner)
      }
    }
    Some('*') | Some('+') | Some('?') =>
      raise InvalidRoute("unexpected quantifier in route regex")
    Some(c) => {
      ignore(self.next())
      Some(RLit(c))
    }
  }
}

///|
fn RegexParser::parse_seq(self : RegexParser) -> RegexNode raise FindMyWayError {
  let items : Array[RegexNode] = []
  while self.parse_atom() is Some(atom) {
    let mut node = atom
    match self.peek() {
      Some('*') => {
        ignore(self.next())
        let is_lazy = if self.peek() == Some('?') {
          ignore(self.next())
          true
        } else {
          false
        }
        node = RRepeat(node, 0, None, is_lazy)
      }
      Some('+') => {
        ignore(self.next())
        let is_lazy = if self.peek() == Some('?') {
          ignore(self.next())
          true
        } else {
          false
        }
        node = RRepeat(node, 1, None, is_lazy)
      }
      Some('?') => {
        ignore(self.next())
        let is_lazy = if self.peek() == Some('?') {
          ignore(self.next())
          true
        } else {
          false
        }
        node = RRepeat(node, 0, Some(1), is_lazy)
      }
      Some('{') =>
        if self.parse_quantifier_brace() is Some((min_v, max_v)) {
          let is_lazy = if self.peek() == Some('?') {
            ignore(self.next())
            true
          } else {
            false
          }
          node = RRepeat(node, min_v, max_v, is_lazy)
        }
      _ => ()
    }
    items.push(node)
  }
  if items.is_empty() {
    REmpty
  } else if items.length() == 1 {
    items[0]
  } else {
    RSeq(items)
  }
}

///|
fn RegexParser::parse_alt(self : RegexParser) -> RegexNode raise FindMyWayError {
  let branches : Array[RegexNode] = [self.parse_seq()]
  while self.peek() == Some('|') {
    ignore(self.next())
    branches.push(self.parse_seq())
  }
  if branches.length() == 1 {
    branches[0]
  } else {
    RAlt(branches)
  }
}

///|
fn compile_route_regex(src : String) -> RegexNode raise FindMyWayError {
  let parser : RegexParser = { chars: src.to_array(), pos: 0, }
  let node = parser.parse_alt()
  if parser.pos != parser.chars.length() {
    raise InvalidRoute("unexpected token in route regex: \{src}")
  }
  node
}

///|
fn regex_eval(
  node : RegexNode,
  chars : Array[Char],
  pos : Int32,
  lo : Int32,
  hi : Int32,
  fuel : Ref[Int32],
) -> Array[Int32] {
  if fuel.val <= 0 {
    return []
  }
  fuel.val = fuel.val - 1
  match node {
    REmpty => [pos]
    RStart => if pos == lo { [pos] } else { [] }
    REnd => if pos == hi { [pos] } else { [] }
    RLit(expected) =>
      if pos < hi && chars[pos] == expected {
        [pos + 1]
      } else {
        []
      }
    RAny => if pos < hi && chars[pos] != '\n' { [pos + 1] } else { [] }
    RClass(negated, items) => {
      if pos >= hi {
        return []
      }
      let c = chars[pos]
      let mut matched = false
      for item in items {
        if match_char_class_item(item, c) {
          matched = true
          break
        }
      }
      if matched != negated {
        [pos + 1]
      } else {
        []
      }
    }
    RLookahead(positive, inner) => {
      let ok = !regex_eval(inner, chars, pos, lo, hi, fuel).is_empty()
      if ok == positive {
        [pos]
      } else {
        []
      }
    }
    RAlt(branches) => {
      let out : Array[Int32] = []
      let seen : Map[Int32, Bool] = Map([])
      for b in branches {
        for next_pos in regex_eval(b, chars, pos, lo, hi, fuel) {
          if !seen.contains(next_pos) {
            seen[next_pos] = true
            out.push(next_pos)
          }
        }
      }
      out
    }
    RSeq(nodes) => {
      let mut frontier : Array[Int32] = [pos]
      for sub_node in nodes {
        if frontier.is_empty() {
          return []
        }
        let next_frontier : Array[Int32] = []
        let seen : Map[Int32, Bool] = Map([])
        for p in frontier {
          for np in regex_eval(sub_node, chars, p, lo, hi, fuel) {
            if !seen.contains(np) {
              seen[np] = true
              next_frontier.push(np)
            }
          }
        }
        frontier = next_frontier
      }
      frontier
    }
    RRepeat(inner, min_v, max_v, is_lazy) => {
      let layers : Array[Array[Int32]] = []
      let mut current : Array[Int32] = [pos]
      let mut count = 0
      while true {
        if count >= min_v {
          layers.push(current)
        }
        if max_v is Some(mx) && count >= mx {
          break
        }
        let next_layer : Array[Int32] = []
        let seen : Map[Int32, Bool] = Map([])
        for p in current {
          for np in regex_eval(inner, chars, p, lo, hi, fuel) {
            if np > p || count < min_v {
              if !seen.contains(np) {
                seen[np] = true
                next_layer.push(np)
              }
            }
          }
        }
        if next_layer.is_empty() {
          break
        }
        current = next_layer
        count = count + 1
      }
      let out : Array[Int32] = []
      let seen : Map[Int32, Bool] = Map([])
      if is_lazy {
        for layer in layers {
          for p in layer {
            if !seen.contains(p) {
              seen[p] = true
              out.push(p)
            }
          }
        }
      } else {
        for i = layers.length() - 1; i >= 0; i = i - 1 {
          for p in layers[i] {
            if !seen.contains(p) {
              seen[p] = true
              out.push(p)
            }
          }
        }
      }
      out
    }
  }
}

///|
fn regex_match_full(
  node : RegexNode,
  chars : Array[Char],
  lo : Int32,
  hi : Int32,
) -> Bool {
  let fuel : Ref[Int32] = { val: 50000, }
  let ends = regex_eval(node, chars, lo, lo, hi, fuel)
  for e in ends {
    if e == hi {
      return true
    }
  }
  false
}

///|
fn fmw_split_url(
  url : String,
  use_semicolon_delimiter : Bool,
) -> (String, String) {
  let mut target = url
  if !target.has_prefix("/") {
    if target.has_prefix("http://") || target.has_prefix("https://") {
      let scheme_len = if target.has_prefix("https://") { 8 } else { 7 }
      let rest = sub(target, scheme_len, target.length())
      match rest.find("/") {
        Some(slash) => target = sub(rest, slash, rest.length())
        None => target = "/"
      }
    }
  }
  let chars = target.to_array()
  for i = 0; i < chars.length(); i = i + 1 {
    let c = chars[i]
    if c == '?' || c == '#' || (use_semicolon_delimiter && c == ';') {
      return (
        slice_chars(chars, 0, i),
        slice_chars(chars, i + 1, chars.length()),
      )
    }
  }
  (target, "")
}

///|
fn fmw_normalize_path(path : String, config : RouterConfig) -> String {
  let mut p = if path == "" { "/" } else { path }
  if config.ignore_duplicate_slashes {
    let sb = StringBuilder()
    let mut prev_slash = false
    for c in p {
      if c == '/' {
        if !prev_slash {
          sb.write_char(c)
        }
        prev_slash = true
      } else {
        sb.write_char(c)
        prev_slash = false
      }
    }
    p = sb.to_string()
  }
  if config.ignore_trailing_slash && p.length() > 1 && p.has_suffix("/") {
    p = sub(p, 0, p.length() - 1)
  }
  p
}

///|
fn fmw_raw_segments(path : String, config : RouterConfig) -> Array[String] {
  let norm = fmw_normalize_path(path, config)
  if norm == "/" {
    return []
  }
  let stripped = if norm.has_prefix("/") {
    sub(norm, 1, norm.length())
  } else {
    norm
  }
  split_str(stripped, "/")
}

///|
fn fmw_unescape_colons(s : String) -> String {
  if !s.contains("::") {
    return s
  }
  let chars = s.to_array()
  let sb = StringBuilder()
  let mut i = 0
  while i < chars.length() {
    if chars[i] == ':' && i + 1 < chars.length() && chars[i + 1] == ':' {
      sb.write_char(':')
      i = i + 2
    } else {
      sb.write_char(chars[i])
      i = i + 1
    }
  }
  sb.to_string()
}

///|
fn fmw_has_unescaped_colon(s : String) -> Bool {
  let chars = s.to_array()
  let mut i = 0
  while i < chars.length() {
    if chars[i] == ':' {
      if i + 1 < chars.length() && chars[i + 1] == ':' {
        i = i + 2
      } else {
        return true
      }
    } else {
      i = i + 1
    }
  }
  false
}

///|
fn fmw_find_closing_paren(
  chars : Array[Char],
  open_idx : Int32,
) -> Int32 raise FindMyWayError {
  let mut depth = 0
  let mut i = open_idx
  while i < chars.length() {
    let c = chars[i]
    if c == '\\' {
      i = i + 2
      continue
    }
    if c == '(' {
      depth = depth + 1
    } else if c == ')' {
      depth = depth - 1
      if depth == 0 {
        return i
      }
    }
    i = i + 1
  }
  raise InvalidRoute("unclosed regex parenthesis in route pattern")
}

///|
fn fmw_trim_regex_anchors(raw : String) -> String {
  let mut s = raw
  if s.has_prefix("^") {
    s = sub(s, 1, s.length())
  }
  if s.has_suffix("$") && !s.has_suffix("\\$") {
    s = sub(s, 0, s.length() - 1)
  }
  s
}

///|
fn fmw_expand_optional_paths(
  path : String,
) -> Array[String] raise FindMyWayError {
  let chars = path.to_array()
  let n = chars.length()
  let mut i = 0
  while i < n {
    if chars[i] == '/' &&
      i + 1 < n &&
      chars[i + 1] == ':' &&
      !(i + 2 < n && chars[i + 2] == ':') {
      let slash_pos = i
      let mut j = i + 2
      let mut in_paren = 0
      while j < n && (in_paren > 0 || chars[j] != '/') {
        if chars[j] == '\\' && j + 1 < n {
          j = j + 2
          continue
        }
        if chars[j] == '(' {
          in_paren = in_paren + 1
          j = j + 1
          continue
        }
        if chars[j] == ')' && in_paren > 0 {
          in_paren = in_paren - 1
          j = j + 1
          continue
        }
        if in_paren == 0 && chars[j] == '?' {
          let trailing_slash = if j + 1 == n {
            ""
          } else if j + 2 == n && chars[j + 1] == '/' {
            "/"
          } else {
            raise InvalidRoute(
              "Optional parameter must be the last parameter of the path: \{path}",
            )
          }
          let path_full = slice_chars(chars, 0, j) + trailing_slash
          let base_opt = slice_chars(chars, 0, slash_pos) + trailing_slash
          let path_opt = if base_opt == "" { "/" } else { base_opt }
          return [path_full, path_opt]
        }
        j = j + 1
      }
      i = j
    } else {
      i = i + 1
    }
  }
  [path]
}

///|
fn fmw_parse_single_segment(
  part : String,
  config : RouterConfig,
) -> PathSegment raise FindMyWayError {
  if part == "*" {
    return Wildcard("*")
  }
  if part.has_prefix("*") {
    let name = sub(part, 1, part.length())
    return Wildcard(if name == "" { "*" } else { name })
  }
  if !fmw_has_unescaped_colon(part) {
    let unescaped = fmw_unescape_colons(part)
    let literal = if config.case_sensitive {
      unescaped
    } else {
      unescaped.to_lower()
    }
    return Static(literal)
  }
  let chars = part.to_array()
  let n = chars.length()
  let seg_parts : Array[SegPart] = []
  let mut i = 0
  while i < n {
    // Collect any static text up to the next unescaped ':'
    let lit_sb = StringBuilder()
    while i < n {
      if chars[i] == ':' {
        if i + 1 < n && chars[i + 1] == ':' {
          lit_sb.write_char(':')
          i = i + 2
        } else {
          break
        }
      } else {
        lit_sb.write_char(chars[i])
        i = i + 1
      }
    }
    let lit_str = lit_sb.to_string()
    if lit_str != "" {
      seg_parts.push(Lit(lit_str))
    }
    if i >= n {
      break
    }
    // Now chars[i] == ':' (unescaped)
    i = i + 1
    let name_start = i
    while i < n &&
          chars[i] != '(' &&
          chars[i] != '-' &&
          chars[i] != '.' &&
          chars[i] != ':' {
      i = i + 1
    }
    let param_name = slice_chars(chars, name_start, i)
    if param_name == "" {
      raise InvalidRoute("empty parameter name in segment: \{part}")
    }
    if i < n && chars[i] == '(' {
      let close_idx = fmw_find_closing_paren(chars, i)
      let raw_rx = slice_chars(chars, i + 1, close_idx)
      let compiled = compile_route_regex(fmw_trim_regex_anchors(raw_rx))
      seg_parts.push(RegexParam(param_name, compiled))
      i = close_idx + 1
    } else {
      seg_parts.push(PlainParam(param_name))
    }
  }
  if seg_parts.length() == 1 && seg_parts[0] is PlainParam(name) {
    return Param(name)
  }
  let static_prefix = match seg_parts[0] {
    Lit(s) => s
    _ => ""
  }
  let static_suffix = match seg_parts[seg_parts.length() - 1] {
    Lit(s) => s
    _ => ""
  }
  Complex(seg_parts, static_prefix, static_suffix)
}

///|
fn fmw_canonical_segment(seg : PathSegment, case_sensitive : Bool) -> String {
  match seg {
    Static(s) => s
    Param(_) => ":"
    Wildcard(_) => "*"
    Complex(parts, _, _) => {
      let sb = StringBuilder()
      for p in parts {
        match p {
          Lit(s) =>
            sb.write_string(if case_sensitive { s } else { s.to_lower() })
          PlainParam(_) | RegexParam(_, _) => sb.write_string(":()")
        }
      }
      sb.to_string()
    }
  }
}

///|
fn fmw_parse_pattern(
  path : String,
  config : RouterConfig,
) -> (Array[PathSegment], String) raise FindMyWayError {
  if path == "*" {
    return ([Wildcard("*")], "/*")
  }
  let parts = fmw_raw_segments(path, config)
  let segments : Array[PathSegment] = []
  let canon_parts : Array[String] = []
  for idx = 0; idx < parts.length(); idx = idx + 1 {
    let seg = fmw_parse_single_segment(parts[idx], config)
    if seg is Wildcard(_) && idx != parts.length() - 1 {
      raise InvalidRoute(
        "Wildcard must be the last segment in the route: \{path}",
      )
    }
    segments.push(seg)
    canon_parts.push(fmw_canonical_segment(seg, config.case_sensitive))
  }
  let canonical = "/" + canon_parts.join("/")
  (segments, canonical)
}

///|
fn fmw_lit_matches_at(
  chars : Array[Char],
  pos : Int32,
  hi : Int32,
  lit_chars : Array[Char],
  case_sensitive : Bool,
) -> Bool {
  let len = lit_chars.length()
  if pos + len > hi {
    return false
  }
  for k = 0; k < len; k = k + 1 {
    let a = chars[pos + k]
    let b = lit_chars[k]
    if case_sensitive {
      if a != b {
        return false
      }
    } else if a.to_ascii_lowercase() != b.to_ascii_lowercase() {
      return false
    }
  }
  true
}

///|
fn fmw_slice_contains_sep(
  chars : Array[Char],
  lo : Int32,
  hi : Int32,
  sep_chars : Array[Char],
  case_sensitive : Bool,
) -> Bool {
  let slen = sep_chars.length()
  if slen == 0 || hi - lo < slen {
    return false
  }
  for i = lo; i <= hi - slen; i = i + 1 {
    if fmw_lit_matches_at(chars, i, hi, sep_chars, case_sensitive) {
      return true
    }
  }
  false
}

///|
fn fmw_match_complex_segment(
  parts : Array[SegPart],
  raw_seg : String,
  config : RouterConfig,
) -> Array[(String, String)]? {
  guard percent_decode(raw_seg) is Some(seg) else { return None }
  let chars = seg.to_array()
  let n = chars.length()
  let mut lo = 0
  let mut hi = n
  let mut p_lo = 0
  let mut p_hi = parts.length()
  if p_lo < p_hi && parts[p_lo] is Lit(pref) {
    let pref_chars = pref.to_array()
    if !fmw_lit_matches_at(chars, lo, hi, pref_chars, config.case_sensitive) {
      return None
    }
    lo = lo + pref_chars.length()
    p_lo = p_lo + 1
  }
  if p_lo < p_hi && parts[p_hi - 1] is Lit(suf) {
    let suf_chars = suf.to_array()
    let slen = suf_chars.length()
    if hi - lo < slen ||
      !fmw_lit_matches_at(
        chars,
        hi - slen,
        hi,
        suf_chars,
        config.case_sensitive,
      ) {
      return None
    }
    hi = hi - slen
    p_hi = p_hi - 1
  }
  let captured : Array[(String, String)] = []
  let failed : Map[Int32, Bool] = Map([])
  let stride = n + 1

  fn backtrack(
    idx : Int32,
    pos : Int32,
    prev_sep : String?,
    from_plain : Bool,
  ) -> Bool {
    if idx == p_hi {
      return pos == hi
    }
    let key = idx * stride + pos
    if failed.contains(key) {
      return false
    }
    let is_last = idx == p_hi - 1
    match parts[idx] {
      Lit(lit) => {
        let lit_chars = lit.to_array()
        if !fmw_lit_matches_at(chars, pos, hi, lit_chars, config.case_sensitive) {
          failed[key] = true
          return false
        }
        let next_sep = if from_plain { Some(lit) } else { None }
        if backtrack(idx + 1, pos + lit_chars.length(), next_sep, false) {
          return true
        }
        failed[key] = true
        false
      }
      PlainParam(name) => {
        let restricted_sep : Array[Char]? = match prev_sep {
          Some(s) => Some(s.to_array())
          None => None
        }
        if is_last {
          if hi - pos > config.max_param_length {
            failed[key] = true
            return false
          }
          if restricted_sep is Some(sep_chars) {
            let exact_sep = hi - pos == sep_chars.length() &&
              fmw_lit_matches_at(
                chars,
                pos,
                hi,
                sep_chars,
                config.case_sensitive,
              )
            if !exact_sep &&
              fmw_slice_contains_sep(
                chars,
                pos,
                hi,
                sep_chars,
                config.case_sensitive,
              ) {
              failed[key] = true
              return false
            }
          }
          captured.push((name, slice_chars(chars, pos, hi)))
          return true
        }
        let max_end = if pos + config.max_param_length < hi {
          pos + config.max_param_length
        } else {
          hi
        }
        let next_lit_chars : Array[Char]? = match parts[idx + 1] {
          Lit(s) => Some(s.to_array())
          _ => None
        }
        for end = pos; end <= max_end; end = end + 1 {
          if next_lit_chars is Some(nl) &&
            !fmw_lit_matches_at(chars, end, hi, nl, config.case_sensitive) {
            continue
          }
          if restricted_sep is Some(sep_chars) {
            let exact_sep = end - pos == sep_chars.length() &&
              fmw_lit_matches_at(
                chars,
                pos,
                end,
                sep_chars,
                config.case_sensitive,
              )
            if !exact_sep &&
              fmw_slice_contains_sep(
                chars,
                pos,
                end,
                sep_chars,
                config.case_sensitive,
              ) {
              continue
            }
          }
          let mark = captured.length()
          captured.push((name, slice_chars(chars, pos, end)))
          if backtrack(idx + 1, end, None, true) {
            return true
          }
          while captured.length() > mark {
            ignore(captured.pop())
          }
        }
        failed[key] = true
        false
      }
      RegexParam(name, rx) => {
        if is_last {
          if hi - pos > config.max_param_length {
            failed[key] = true
            return false
          }
          if regex_match_full(rx, chars, pos, hi) {
            captured.push((name, slice_chars(chars, pos, hi)))
            return true
          }
          failed[key] = true
          return false
        }
        let max_end = if pos + config.max_param_length < hi {
          pos + config.max_param_length
        } else {
          hi
        }
        let next_lit_chars : Array[Char]? = match parts[idx + 1] {
          Lit(s) => Some(s.to_array())
          _ => None
        }
        for end = max_end; end >= pos; end = end - 1 {
          if next_lit_chars is Some(nl) &&
            !fmw_lit_matches_at(chars, end, hi, nl, config.case_sensitive) {
            continue
          }
          if regex_match_full(rx, chars, pos, end) {
            let mark = captured.length()
            captured.push((name, slice_chars(chars, pos, end)))
            // RegexParam resets safety (from_plain = false) for next param
            if backtrack(idx + 1, end, None, false) {
              return true
            }
            while captured.length() > mark {
              ignore(captured.pop())
            }
          }
        }
        failed[key] = true
        false
      }
    }
  }

  // Note: the first param in the segment is always safe (prev_sep = None),
  // even when preceded by a static prefix like /foo/my-:param.
  if backtrack(p_lo, lo, None, false) {
    Some(captured)
  } else {
    None
  }
}

///|
fn fmw_match_segments(
  pattern : Array[PathSegment],
  actual : Array[String],
  config : RouterConfig,
) -> Map[String, String]? {
  let params : Map[String, String] = Map([])
  let mut i = 0
  while i < pattern.length() {
    match pattern[i] {
      Wildcard(name) => {
        let rest : Array[String] = []
        for j = i; j < actual.length(); j = j + 1 {
          guard percent_decode(actual[j]) is Some(decoded) else { return None }
          rest.push(decoded)
        }
        let joined = rest.join("/")
        params["*"] = joined
        if name != "*" {
          params[name] = joined
        }
        return Some(params)
      }
      Static(expected) => {
        if i >= actual.length() {
          return None
        }
        let candidate = if config.decode_static_path {
          match percent_decode(actual[i]) {
            Some(d) => d
            None => return None
          }
        } else {
          actual[i]
        }
        let compared = if config.case_sensitive {
          candidate
        } else {
          candidate.to_lower()
        }
        if compared != expected {
          return None
        }
        i = i + 1
      }
      Complex(parts, _, _) => {
        if i >= actual.length() {
          return None
        }
        guard fmw_match_complex_segment(parts, actual[i], config)
          is Some(extracted) else {
          return None
        }
        for pair in extracted {
          params[pair.0] = pair.1
        }
        i = i + 1
      }
      Param(name) => {
        if i >= actual.length() {
          return None
        }
        guard percent_decode(actual[i]) is Some(decoded) else { return None }
        if decoded.length() > config.max_param_length {
          return None
        }
        params[name] = decoded
        i = i + 1
      }
    }
  }
  if i == actual.length() {
    Some(params)
  } else {
    None
  }
}

///|
fn fmw_segment_rank(seg : PathSegment) -> Int32 {
  match seg {
    Static(_) => 4
    Complex(_, _, _) => 3
    Param(_) => 2
    Wildcard(_) => 1
  }
}

///|
fn fmw_complex_static_len(parts : Array[SegPart]) -> Int32 {
  let mut total = 0
  for p in parts {
    if p is Lit(s) {
      total = total + s.length()
    }
  }
  total
}

///|
/// Left-to-right radix priority comparison of two matched routes.
/// Returns > 0 if `a` beats `b`, < 0 if `b` beats `a`, 0 on exact tie.
fn fmw_compare_priority(
  a : Array[PathSegment],
  a_explicit_method : Bool,
  b : Array[PathSegment],
  b_explicit_method : Bool,
) -> Int32 {
  let min_len = if a.length() < b.length() { a.length() } else { b.length() }
  for i = 0; i < min_len; i = i + 1 {
    let ra = fmw_segment_rank(a[i])
    let rb = fmw_segment_rank(b[i])
    if ra != rb {
      return ra - rb
    }
    match (a[i], b[i]) {
      (Complex(pa, pref_a, suf_a), Complex(pb, pref_b, suf_b)) => {
        if suf_a.length() != suf_b.length() {
          return suf_a.length() - suf_b.length()
        }
        if pref_a.length() != pref_b.length() {
          return pref_a.length() - pref_b.length()
        }
        let la = fmw_complex_static_len(pa)
        let lb = fmw_complex_static_len(pb)
        if la != lb {
          return la - lb
        }
      }
      _ => ()
    }
  }
  // Exact match beats trailing wildcard matching empty remainder
  if a.length() != b.length() {
    if a.length() < b.length() && b[a.length()] is Wildcard(_) {
      return 1
    }
    if b.length() < a.length() && a[b.length()] is Wildcard(_) {
      return -1
    }
  }
  let ma = if a_explicit_method { 1 } else { 0 }
  let mb = if b_explicit_method { 1 } else { 0 }
  ma - mb
}

///|
fn[A] FindMyWay::register_single(
  self : FindMyWay[A],
  http_method : HttpMethod?,
  path : String,
  handler : A,
) -> Unit raise FindMyWayError {
  let (segments, canonical_pattern) = fmw_parse_pattern(path, self.config)
  for existing in self.entries {
    if existing.http_method == http_method &&
      existing.canonical_pattern == canonical_pattern {
      raise DuplicateRoute(
        "Route already declared for pattern '\{canonical_pattern}'",
      )
    }
  }
  self.entries.push({ http_method, canonical_pattern, segments, handler, })
}

///|
/// Register a handler for a specific HTTP method and path pattern.
/// Raises `FindMyWayError` on invalid optional parameters, malformed regexes,
/// or duplicate/colliding route patterns.
pub fn[A] FindMyWay::on(
  self : FindMyWay[A],
  http_method : HttpMethod,
  path : String,
  handler : A,
) -> Unit raise FindMyWayError {
  let expanded = fmw_expand_optional_paths(path)
  for p in expanded {
    self.register_single(Some(http_method), p, handler)
  }
}

///|
/// Register a handler matching any HTTP method at path pattern.
/// Raises `FindMyWayError` on invalid optional parameters, malformed regexes,
/// or duplicate/colliding route patterns.
pub fn[A] FindMyWay::all(
  self : FindMyWay[A],
  path : String,
  handler : A,
) -> Unit raise FindMyWayError {
  let expanded = fmw_expand_optional_paths(path)
  for p in expanded {
    self.register_single(None, p, handler)
  }
}

///|
/// Look up the best matching route for http_method and url.
pub fn[A] FindMyWay::find(
  self : FindMyWay[A],
  http_method : HttpMethod,
  url : String,
) -> FindResult[A]? {
  let (raw_path, query) = fmw_split_url(
    url,
    self.config.use_semicolon_delimiter,
  )
  let actual = fmw_raw_segments(raw_path, self.config)
  let mut best_entry : FindMyWayEntry[A]? = None
  let mut best_params : Map[String, String]? = None
  for entry in self.entries {
    let method_ok = match entry.http_method {
      Some(m) => m == http_method
      None => true
    }
    if !method_ok {
      continue
    }
    if fmw_match_segments(entry.segments, actual, self.config) is Some(params) {
      let better = match best_entry {
        None => true
        Some(best) =>
          fmw_compare_priority(
            entry.segments,
            entry.http_method is Some(_),
            best.segments,
            best.http_method is Some(_),
          ) >
          0
      }
      if better {
        best_entry = Some(entry)
        best_params = Some(params)
      }
    }
  }
  match (best_entry, best_params) {
    (Some(entry), Some(params)) =>
      Some({
        handler: entry.handler,
        params,
        search_params: UrlParams::from_string(query),
      })
    _ => None
  }
}

///|
/// Check whether any registered route matches http_method and url.
pub fn[A] FindMyWay::has(
  self : FindMyWay[A],
  http_method : HttpMethod,
  url : String,
) -> Bool {
  self.find(http_method, url) is Some(_)
}
