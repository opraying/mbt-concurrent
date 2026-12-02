/// - **Overlay**: builder-values — ES2025 RegExp.escape and pure-MoonBit RegExp matcher.

///|
/// Structured error raised when compiling an invalid `RegExp` pattern or flags string.
#derive(Eq, @debug.Debug)
pub(all) suberror RegExpError {
  InvalidPattern(String)
  InvalidFlags(String)
}

///|
pub impl Show for RegExpError with fn output(self, logger) {
  match self {
    InvalidPattern(msg) => logger.write_string("Invalid RegExp pattern: " + msg)
    InvalidFlags(msg) => logger.write_string("Invalid RegExp flags: " + msg)
  }
}

///|
pub extend RegExpError with Show::{output, to_string}

///|
/// Match result returned by `RegExp::find` and `RegExp::find_all`.
#derive(Eq, @debug.Debug)
pub struct RegExpMatch {
  matched : String
  start : Int32
  end : Int32
  groups : Array[String?]
}

///|
pub impl Show for RegExpMatch with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend RegExpMatch with Show::{output, to_string}

///|
/// Return the matched substring.
pub fn RegExpMatch::matched(self : RegExpMatch) -> String {
  self.matched
}

///|
/// Return the starting character index (0-based) of the match.
pub fn RegExpMatch::start(self : RegExpMatch) -> Int32 {
  self.start
}

///|
/// Return the exclusive ending character index of the match.
pub fn RegExpMatch::end(self : RegExpMatch) -> Int32 {
  self.end
}

///|
/// Return captured group values (`None` for non-participating groups).
pub fn RegExpMatch::groups(self : RegExpMatch) -> Array[String?] {
  self.groups.copy()
}

///|
priv enum RegExpClassItem {
  Single(Int32)
  Range(Int32, Int32)
  Digits(Bool)
  Word(Bool)
  Space(Bool)
}

///|
priv enum RegExpAnchor {
  Start
  End
  WordBoundary
  NonWordBoundary
}

///|
priv enum RegExpNode {
  Empty
  Literal(Int32)
  AnyChar
  CharClass(Array[RegExpClassItem], Bool)
  Anchor(RegExpAnchor)
  Seq(Array[RegExpNode])
  Alt(Array[RegExpNode])
  Group(Int32, RegExpNode)
  Repeat(RegExpNode, Int32, Int32?, Bool)
}

///|
/// Compiled pure-MoonBit regular expression (`native+wasm+js`, zero FFI).
pub struct RegExp {
  priv source : String
  priv flags : String
  priv ignore_case : Bool
  priv multiline : Bool
  priv dot_all : Bool
  priv group_count : Int32
  priv root : RegExpNode
}

///|
pub impl Show for RegExp with fn output(self, logger) {
  logger.write_char('/')
  logger.write_string(self.source)
  logger.write_char('/')
  logger.write_string(self.flags)
}

///|
pub extend RegExp with Show::{output, to_string}

///|
pub impl Eq for RegExp with fn equal(self, other) {
  self.source == other.source && self.flags == other.flags
}

///|
pub impl @debug.Debug for RegExp with fn to_repr(self) {
  @debug.Repr::literal(self.to_string())
}

///|
fn regexp_hex_digit(n : Int32) -> Char {
  if n < 10 {
    Int32::unsafe_to_char(48 + n)
  } else {
    Int32::unsafe_to_char(87 + n)
  }
}

///|
fn regexp_write_hex2(sb : StringBuilder, cp : Int32) -> Unit {
  sb.write_string("\\x")
  sb.write_char(regexp_hex_digit((cp >> 4) & 0xF))
  sb.write_char(regexp_hex_digit(cp & 0xF))
}

///|
fn regexp_write_hex4(sb : StringBuilder, cp : Int32) -> Unit {
  sb.write_string("\\u")
  sb.write_char(regexp_hex_digit((cp >> 12) & 0xF))
  sb.write_char(regexp_hex_digit((cp >> 8) & 0xF))
  sb.write_char(regexp_hex_digit((cp >> 4) & 0xF))
  sb.write_char(regexp_hex_digit(cp & 0xF))
}

///|
fn regexp_is_ascii_alnum(cp : Int32) -> Bool {
  (cp >= 0x30 && cp <= 0x39) ||
  (cp >= 0x41 && cp <= 0x5A) ||
  (cp >= 0x61 && cp <= 0x7A)
}

///|
fn regexp_is_syntax_or_slash(cp : Int32) -> Bool {
  match cp {
    0x5E
    // ^
    | 0x24
    // $
    | 0x5C
    // \
    | 0x2E
    // .
    | 0x2A
    // *
    | 0x2B
    // +
    | 0x3F
    // ?
    | 0x28
    // (
    | 0x29
    // )
    | 0x5B
    // [
    | 0x5D
    // ]
    | 0x7B
    // {
    | 0x7D
    // }
    | 0x7C
    // |
    | 0x2F => true // /
    _ => false
  }
}

///|
fn regexp_is_other_punctuator(cp : Int32) -> Bool {
  match cp {
    0x2C
    // ,
    | 0x2D
    // -
    | 0x3D
    // =
    | 0x3C
    // <
    | 0x3E
    // >
    | 0x23
    // #
    | 0x26
    // &
    | 0x21
    // !
    | 0x25
    // %
    | 0x3A
    // :
    | 0x3B
    // ;
    | 0x40
    // @
    | 0x7E
    // ~
    | 0x27
    // '
    | 0x60
    // `
    | 0x22 => true // "
    _ => false
  }
}

///|
fn regexp_is_unicode_ws_or_lt(cp : Int32) -> Bool {
  cp == 0x20 ||
  cp == 0xA0 ||
  cp == 0x1680 ||
  (cp >= 0x2000 && cp <= 0x200A) ||
  cp == 0x2028 ||
  cp == 0x2029 ||
  cp == 0x202F ||
  cp == 0x205F ||
  cp == 0x3000 ||
  cp == 0xFEFF
}

///|
/// Escape literal text for safe interpolation into a regular expression following
/// ES2025 `RegExp.escape` semantics (leading ASCII digit/letter `\xHH` escaping,
/// syntax character escaping `^$\.*+?()[]{}|/`, control escapes `\t\n\v\f\r`,
/// other punctuators, whitespace/line terminators, and lone surrogates).
pub fn RegExp::escape(input : StringView) -> String {
  let len = input.length()
  if len == 0 {
    return ""
  }
  let sb = StringBuilder()
  let mut i = 0
  let mut is_first = true
  while i < len {
    let cu = input.code_unit_at(i).to_int()
    if cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len {
      let next = input.code_unit_at(i + 1).to_int()
      if next >= 0xDC00 && next <= 0xDFFF {
        let astral = 0x10000 + ((cu - 0xD800) << 10) + (next - 0xDC00)
        sb.write_char(Int32::unsafe_to_char(astral))
        i += 2
        is_first = false
        continue
      }
    }
    if cu >= 0xD800 && cu <= 0xDFFF {
      regexp_write_hex4(sb, cu)
    } else if is_first && regexp_is_ascii_alnum(cu) {
      regexp_write_hex2(sb, cu)
    } else if regexp_is_syntax_or_slash(cu) {
      sb.write_char('\\')
      sb.write_char(Int32::unsafe_to_char(cu))
    } else if cu == 0x09 {
      sb.write_string("\\t")
    } else if cu == 0x0A {
      sb.write_string("\\n")
    } else if cu == 0x0B {
      sb.write_string("\\v")
    } else if cu == 0x0C {
      sb.write_string("\\f")
    } else if cu == 0x0D {
      sb.write_string("\\r")
    } else if regexp_is_other_punctuator(cu) || regexp_is_unicode_ws_or_lt(cu) {
      if cu < 0x100 {
        regexp_write_hex2(sb, cu)
      } else {
        regexp_write_hex4(sb, cu)
      }
    } else {
      sb.write_char(Int32::unsafe_to_char(cu))
    }
    i += 1
    is_first = false
  }
  sb.to_string()
}

///|
fn regexp_parse_hex_val(c : Char) -> Int32? {
  let code = c.to_int()
  if code >= 48 && code <= 57 {
    Some(code - 48)
  } else if code >= 65 && code <= 70 {
    Some(code - 55)
  } else if code >= 97 && code <= 102 {
    Some(code - 87)
  } else {
    None
  }
}

///|
fn regexp_fold_ascii(cp : Int32) -> Int32 {
  if cp >= 65 && cp <= 90 {
    cp + 32
  } else {
    cp
  }
}

///|
fn regexp_is_digit(cp : Int32) -> Bool {
  cp >= 48 && cp <= 57
}

///|
fn regexp_is_word(cp : Int32) -> Bool {
  (cp >= 48 && cp <= 57) ||
  (cp >= 65 && cp <= 90) ||
  (cp >= 97 && cp <= 122) ||
  cp == 95
}

///|
fn regexp_is_space(cp : Int32) -> Bool {
  cp == 0x09 ||
  cp == 0x0A ||
  cp == 0x0B ||
  cp == 0x0C ||
  cp == 0x0D ||
  regexp_is_unicode_ws_or_lt(cp)
}

///|
fn regexp_is_line_terminator(cp : Int32) -> Bool {
  cp == 0x0A || cp == 0x0D || cp == 0x2028 || cp == 0x2029
}

///|
priv struct RegExpParser {
  chars : Array[Char]
  mut pos : Int32
  mut group_count : Int32
}

///|
fn RegExpParser::peek(self : RegExpParser) -> Char? {
  if self.pos < self.chars.length() {
    Some(self.chars[self.pos])
  } else {
    None
  }
}

///|
fn RegExpParser::next(self : RegExpParser) -> Char? {
  if self.pos < self.chars.length() {
    let c = self.chars[self.pos]
    self.pos += 1
    Some(c)
  } else {
    None
  }
}

///|
fn RegExpParser::parse_hex_fixed(
  self : RegExpParser,
  count : Int32,
) -> Int32 raise RegExpError {
  let mut acc = 0
  for _ in 0..<count {
    match self.next() {
      Some(c) =>
        match regexp_parse_hex_val(c) {
          Some(v) => acc = (acc << 4) | v
          None => raise InvalidPattern("invalid hexadecimal escape")
        }
      None => raise InvalidPattern("truncated hexadecimal escape")
    }
  }
  acc
}

///|
fn RegExpParser::parse_escape_char(
  self : RegExpParser,
) -> Int32 raise RegExpError {
  match self.next() {
    None => raise InvalidPattern("trailing backslash")
    Some('t') => 0x09
    Some('n') => 0x0A
    Some('v') => 0x0B
    Some('f') => 0x0C
    Some('r') => 0x0D
    Some('0') => 0x00
    Some('x') => self.parse_hex_fixed(2)
    Some('u') =>
      if self.peek() is Some('{') {
        ignore(self.next())
        let mut acc = 0
        let mut digits = 0
        while self.peek() is Some(c) && c != '}' {
          ignore(self.next())
          match regexp_parse_hex_val(c) {
            Some(v) => {
              acc = (acc << 4) | v
              digits += 1
              if acc > 0x10FFFF {
                raise InvalidPattern("unicode escape out of range")
              }
            }
            None => raise InvalidPattern("invalid unicode escape")
          }
        }
        if digits == 0 || self.next() != Some('}') {
          raise InvalidPattern("unterminated unicode escape")
        }
        acc
      } else {
        self.parse_hex_fixed(4)
      }
    Some(c) => c.to_int()
  }
}

///|
fn RegExpParser::parse_class_item(
  self : RegExpParser,
) -> RegExpClassItem raise RegExpError {
  match self.next() {
    None => raise InvalidPattern("unterminated character class")
    Some('\\') =>
      match self.peek() {
        Some('d') => {
          ignore(self.next())
          Digits(false)
        }
        Some('D') => {
          ignore(self.next())
          Digits(true)
        }
        Some('w') => {
          ignore(self.next())
          Word(false)
        }
        Some('W') => {
          ignore(self.next())
          Word(true)
        }
        Some('s') => {
          ignore(self.next())
          Space(false)
        }
        Some('S') => {
          ignore(self.next())
          Space(true)
        }
        _ => Single(self.parse_escape_char())
      }
    Some(c) => Single(c.to_int())
  }
}

///|
fn RegExpParser::parse_char_class(
  self : RegExpParser,
) -> RegExpNode raise RegExpError {
  let negated = if self.peek() is Some('^') {
    ignore(self.next())
    true
  } else {
    false
  }
  let items : Array[RegExpClassItem] = []
  while true {
    match self.peek() {
      None => raise InvalidPattern("unterminated character class")
      Some(']') => {
        ignore(self.next())
        break
      }
      _ => {
        let first = self.parse_class_item()
        if self.peek() is Some('-') &&
          self.pos + 1 < self.chars.length() &&
          self.chars[self.pos + 1] != ']' {
          ignore(self.next())
          let second = self.parse_class_item()
          match (first, second) {
            (Single(lo), Single(hi)) => {
              if lo > hi {
                raise InvalidPattern("character class range out of order")
              }
              items.push(Range(lo, hi))
            }
            _ => raise InvalidPattern("invalid character class range")
          }
        } else {
          items.push(first)
        }
      }
    }
  }
  CharClass(items, negated)
}

///|
fn RegExpParser::parse_uint(self : RegExpParser) -> Int32? {
  let start = self.pos
  let mut acc = 0
  while self.peek() is Some(c) && c >= '0' && c <= '9' {
    ignore(self.next())
    acc = acc * 10 + (c.to_int() - 48)
  }
  if self.pos == start {
    None
  } else {
    Some(acc)
  }
}

///|
fn RegExpParser::parse_quantifier(
  self : RegExpParser,
  atom : RegExpNode,
) -> RegExpNode raise RegExpError {
  match self.peek() {
    Some('*') => {
      ignore(self.next())
      let lazy_ = if self.peek() is Some('?') {
        ignore(self.next())
        true
      } else {
        false
      }
      Repeat(atom, 0, None, lazy_)
    }
    Some('+') => {
      ignore(self.next())
      let lazy_ = if self.peek() is Some('?') {
        ignore(self.next())
        true
      } else {
        false
      }
      Repeat(atom, 1, None, lazy_)
    }
    Some('?') => {
      ignore(self.next())
      let lazy_ = if self.peek() is Some('?') {
        ignore(self.next())
        true
      } else {
        false
      }
      Repeat(atom, 0, Some(1), lazy_)
    }
    Some('{') => {
      let saved = self.pos
      ignore(self.next())
      match self.parse_uint() {
        None => {
          self.pos = saved
          atom
        }
        Some(min_count) => {
          let max_count : Int32? = if self.peek() is Some(',') {
            ignore(self.next())
            self.parse_uint()
          } else {
            Some(min_count)
          }
          if self.peek() != Some('}') {
            self.pos = saved
            return atom
          }
          ignore(self.next())
          if max_count is Some(hi) && hi < min_count {
            raise InvalidPattern("quantifier upper bound smaller than lower")
          }
          let lazy_ = if self.peek() is Some('?') {
            ignore(self.next())
            true
          } else {
            false
          }
          Repeat(atom, min_count, max_count, lazy_)
        }
      }
    }
    _ => atom
  }
}

///|
fn RegExpParser::parse_atom(
  self : RegExpParser,
) -> RegExpNode? raise RegExpError {
  match self.peek() {
    None | Some('|') | Some(')') => None
    Some('*') | Some('+') | Some('?') =>
      raise InvalidPattern("nothing to repeat")
    Some('^') => {
      ignore(self.next())
      Some(Anchor(Start))
    }
    Some('$') => {
      ignore(self.next())
      Some(Anchor(End))
    }
    Some('.') => {
      ignore(self.next())
      Some(AnyChar)
    }
    Some('[') => {
      ignore(self.next())
      Some(self.parse_char_class())
    }
    Some('(') => {
      ignore(self.next())
      let capturing = if self.peek() is Some('?') {
        ignore(self.next())
        if self.next() != Some(':') {
          raise InvalidPattern("unsupported group syntax")
        }
        false
      } else {
        true
      }
      let idx = if capturing {
        let g = self.group_count
        self.group_count += 1
        g
      } else {
        -1
      }
      let inner = self.parse_alt()
      if self.next() != Some(')') {
        raise InvalidPattern("unmatched '('")
      }
      if capturing {
        Some(Group(idx, inner))
      } else {
        Some(inner)
      }
    }
    Some('\\') => {
      ignore(self.next())
      match self.peek() {
        Some('d') => {
          ignore(self.next())
          Some(CharClass([Digits(false)], false))
        }
        Some('D') => {
          ignore(self.next())
          Some(CharClass([Digits(true)], false))
        }
        Some('w') => {
          ignore(self.next())
          Some(CharClass([Word(false)], false))
        }
        Some('W') => {
          ignore(self.next())
          Some(CharClass([Word(true)], false))
        }
        Some('s') => {
          ignore(self.next())
          Some(CharClass([Space(false)], false))
        }
        Some('S') => {
          ignore(self.next())
          Some(CharClass([Space(true)], false))
        }
        Some('b') => {
          ignore(self.next())
          Some(Anchor(WordBoundary))
        }
        Some('B') => {
          ignore(self.next())
          Some(Anchor(NonWordBoundary))
        }
        _ => Some(Literal(self.parse_escape_char()))
      }
    }
    Some(c) => {
      ignore(self.next())
      Some(Literal(c.to_int()))
    }
  }
}

///|
fn RegExpParser::parse_seq(self : RegExpParser) -> RegExpNode raise RegExpError {
  let parts : Array[RegExpNode] = []
  while self.parse_atom() is Some(atom) {
    let quantified = match atom {
      Anchor(_) => atom
      _ => self.parse_quantifier(atom)
    }
    parts.push(quantified)
  }
  match parts.length() {
    0 => Empty
    1 => parts[0]
    _ => Seq(parts)
  }
}

///|
fn RegExpParser::parse_alt(self : RegExpParser) -> RegExpNode raise RegExpError {
  let branches : Array[RegExpNode] = [self.parse_seq()]
  while self.peek() is Some('|') {
    ignore(self.next())
    branches.push(self.parse_seq())
  }
  if branches.length() == 1 {
    branches[0]
  } else {
    Alt(branches)
  }
}

///|
fn regexp_parse_flags(
  flags : StringView,
) -> (String, Bool, Bool, Bool) raise RegExpError {
  let mut has_g = false
  let mut has_i = false
  let mut has_m = false
  let mut has_s = false
  let mut has_u = false
  let mut has_y = false
  for c in flags {
    match c {
      'g' =>
        if has_g {
          raise InvalidFlags("duplicate flag 'g'")
        } else {
          has_g = true
        }
      'i' =>
        if has_i {
          raise InvalidFlags("duplicate flag 'i'")
        } else {
          has_i = true
        }
      'm' =>
        if has_m {
          raise InvalidFlags("duplicate flag 'm'")
        } else {
          has_m = true
        }
      's' =>
        if has_s {
          raise InvalidFlags("duplicate flag 's'")
        } else {
          has_s = true
        }
      'u' =>
        if has_u {
          raise InvalidFlags("duplicate flag 'u'")
        } else {
          has_u = true
        }
      'y' =>
        if has_y {
          raise InvalidFlags("duplicate flag 'y'")
        } else {
          has_y = true
        }
      _ => raise InvalidFlags("unsupported flag '\{c}'")
    }
  }
  let sb = StringBuilder()
  if has_g {
    sb.write_char('g')
  }
  if has_i {
    sb.write_char('i')
  }
  if has_m {
    sb.write_char('m')
  }
  if has_s {
    sb.write_char('s')
  }
  if has_u {
    sb.write_char('u')
  }
  if has_y {
    sb.write_char('y')
  }
  (sb.to_string(), has_i, has_m, has_s)
}

///|
/// Compile a regular expression `pattern` with optional `flags` (`g`, `i`, `m`, `s`, `u`, `y`).
pub fn RegExp::new(
  pattern : StringView,
  flags~ : StringView = "",
) -> RegExp raise RegExpError {
  let (norm_flags, ignore_case, multiline, dot_all) = regexp_parse_flags(flags)
  let chars : Array[Char] = pattern.iter().collect()
  let parser : RegExpParser = { chars, pos: 0, group_count: 0, }
  let root = parser.parse_alt()
  if parser.pos < parser.chars.length() {
    raise InvalidPattern("unexpected ')'")
  }
  {
    source: pattern.to_owned(),
    flags: norm_flags,
    ignore_case,
    multiline,
    dot_all,
    group_count: parser.group_count,
    root,
  }
}

///|
/// Alias for `RegExp::new`: compile `pattern` with optional `flags`.
pub fn RegExp::compile(
  pattern : StringView,
  flags~ : StringView = "",
) -> RegExp raise RegExpError {
  RegExp::new(pattern, flags~)
}

///|
/// Return the original pattern source string.
pub fn RegExp::source(self : RegExp) -> String {
  self.source
}

///|
/// Return the normalized canonical flags string.
pub fn RegExp::flags(self : RegExp) -> String {
  self.flags
}

///|
fn RegExp::match_char_item(
  self : RegExp,
  item : RegExpClassItem,
  cp : Int32,
) -> Bool {
  match item {
    Single(target) =>
      if self.ignore_case {
        regexp_fold_ascii(cp) == regexp_fold_ascii(target)
      } else {
        cp == target
      }
    Range(lo, hi) =>
      if self.ignore_case {
        let folded = regexp_fold_ascii(cp)
        let f_lo = regexp_fold_ascii(lo)
        let f_hi = regexp_fold_ascii(hi)
        (cp >= lo && cp <= hi) || (folded >= f_lo && folded <= f_hi)
      } else {
        cp >= lo && cp <= hi
      }
    Digits(neg) => regexp_is_digit(cp) != neg
    Word(neg) => regexp_is_word(cp) != neg
    Space(neg) => regexp_is_space(cp) != neg
  }
}

///|
fn RegExp::match_anchor(
  self : RegExp,
  anchor : RegExpAnchor,
  chars : Array[Int32],
  pos : Int32,
) -> Bool {
  let len = chars.length()
  match anchor {
    Start =>
      pos == 0 || (self.multiline && regexp_is_line_terminator(chars[pos - 1]))
    End =>
      pos == len || (self.multiline && regexp_is_line_terminator(chars[pos]))
    WordBoundary => {
      let left_word = pos > 0 && regexp_is_word(chars[pos - 1])
      let right_word = pos < len && regexp_is_word(chars[pos])
      left_word != right_word
    }
    NonWordBoundary => {
      let left_word = pos > 0 && regexp_is_word(chars[pos - 1])
      let right_word = pos < len && regexp_is_word(chars[pos])
      left_word == right_word
    }
  }
}

///|
priv struct RegExpState {
  pos : Int32
  groups : Array[(Int32, Int32)?]
}

///|
fn RegExp::eval_node(
  self : RegExp,
  node : RegExpNode,
  chars : Array[Int32],
  state : RegExpState,
  cont : (RegExpState) -> RegExpState?,
) -> RegExpState? {
  match node {
    Empty => cont(state)
    Literal(target) => {
      if state.pos >= chars.length() {
        return None
      }
      let actual = chars[state.pos]
      let ok = if self.ignore_case {
        regexp_fold_ascii(actual) == regexp_fold_ascii(target)
      } else {
        actual == target
      }
      if ok {
        cont({ pos: state.pos + 1, groups: state.groups, })
      } else {
        None
      }
    }
    AnyChar => {
      if state.pos >= chars.length() {
        return None
      }
      let actual = chars[state.pos]
      if !self.dot_all && regexp_is_line_terminator(actual) {
        return None
      }
      cont({ pos: state.pos + 1, groups: state.groups, })
    }
    CharClass(items, negated) => {
      if state.pos >= chars.length() {
        return None
      }
      let actual = chars[state.pos]
      let mut found = false
      for item in items {
        if self.match_char_item(item, actual) {
          found = true
          break
        }
      }
      if found != negated {
        cont({ pos: state.pos + 1, groups: state.groups, })
      } else {
        None
      }
    }
    Anchor(anchor) =>
      if self.match_anchor(anchor, chars, state.pos) {
        cont(state)
      } else {
        None
      }
    Seq(parts) => self.eval_seq(parts, 0, chars, state, cont)
    Alt(branches) => {
      for branch in branches {
        if self.eval_node(branch, chars, state, cont) is Some(res) {
          return Some(res)
        }
      }
      None
    }
    Group(idx, inner) => {
      let start_pos = state.pos
      self.eval_node(inner, chars, state, fn(after) {
        let next_groups = after.groups.copy()
        next_groups[idx] = Some((start_pos, after.pos))
        cont({ pos: after.pos, groups: next_groups, })
      })
    }
    Repeat(inner, min_count, max_count, lazy_) =>
      self.eval_repeat(
        inner, min_count, max_count, lazy_, 0, chars, state, cont,
      )
  }
}

///|
fn RegExp::eval_seq(
  self : RegExp,
  parts : Array[RegExpNode],
  idx : Int32,
  chars : Array[Int32],
  state : RegExpState,
  cont : (RegExpState) -> RegExpState?,
) -> RegExpState? {
  if idx >= parts.length() {
    return cont(state)
  }
  self.eval_node(parts[idx], chars, state, fn(next) {
    self.eval_seq(parts, idx + 1, chars, next, cont)
  })
}

///|
fn RegExp::eval_repeat(
  self : RegExp,
  inner : RegExpNode,
  min_count : Int32,
  max_count : Int32?,
  lazy_ : Bool,
  count : Int32,
  chars : Array[Int32],
  state : RegExpState,
  cont : (RegExpState) -> RegExpState?,
) -> RegExpState? {
  if count < min_count {
    return self.eval_node(inner, chars, state, fn(next) {
      self.eval_repeat(
        inner,
        min_count,
        max_count,
        lazy_,
        count + 1,
        chars,
        next,
        cont,
      )
    })
  }
  let can_more = match max_count {
    None => true
    Some(hi) => count < hi
  }
  if !can_more {
    return cont(state)
  }
  if lazy_ {
    if cont(state) is Some(res) {
      return Some(res)
    }
    self.eval_node(inner, chars, state, fn(next) {
      if next.pos == state.pos {
        cont(next)
      } else {
        self.eval_repeat(
          inner,
          min_count,
          max_count,
          lazy_,
          count + 1,
          chars,
          next,
          cont,
        )
      }
    })
  } else {
    let try_more = self.eval_node(inner, chars, state, fn(next) {
      if next.pos == state.pos {
        cont(next)
      } else {
        self.eval_repeat(
          inner,
          min_count,
          max_count,
          lazy_,
          count + 1,
          chars,
          next,
          cont,
        )
      }
    })
    match try_more {
      Some(res) => Some(res)
      None => cont(state)
    }
  }
}

///|
fn regexp_slice_codepoints(
  chars : Array[Int32],
  start : Int32,
  end : Int32,
) -> String {
  let sb = StringBuilder()
  let mut i = start
  while i < end {
    sb.write_char(Int32::unsafe_to_char(chars[i]))
    i += 1
  }
  sb.to_string()
}

///|
fn RegExp::match_from(
  self : RegExp,
  chars : Array[Int32],
  start : Int32,
) -> RegExpMatch? {
  let groups : Array[(Int32, Int32)?] = Array::make(self.group_count, None)
  let init : RegExpState = { pos: start, groups, }
  match self.eval_node(self.root, chars, init, fn(done) { Some(done) }) {
    None => None
    Some(done) => {
      let out_groups : Array[String?] = []
      for g in done.groups {
        match g {
          None => out_groups.push(None)
          Some((gs, ge)) =>
            out_groups.push(Some(regexp_slice_codepoints(chars, gs, ge)))
        }
      }
      Some({
        matched: regexp_slice_codepoints(chars, start, done.pos),
        start,
        end: done.pos,
        groups: out_groups,
      })
    }
  }
}

///|
/// Find the first match of this regular expression in `input`, if any.
pub fn RegExp::find(self : RegExp, input : StringView) -> RegExpMatch? {
  let chars : Array[Int32] = []
  for c in input {
    chars.push(c.to_int())
  }
  let len = chars.length()
  let mut i = 0
  while i <= len {
    if self.match_from(chars, i) is Some(m) {
      return Some(m)
    }
    i += 1
  }
  None
}

///|
/// Return `true` when this regular expression matches anywhere in `input`.
pub fn RegExp::test_(self : RegExp, input : StringView) -> Bool {
  self.find(input) is Some(_)
}

///|
/// Find all non-overlapping matches of this regular expression in `input`.
pub fn RegExp::find_all(
  self : RegExp,
  input : StringView,
) -> Array[RegExpMatch] {
  let chars : Array[Int32] = []
  for c in input {
    chars.push(c.to_int())
  }
  let len = chars.length()
  let out : Array[RegExpMatch] = []
  let mut i = 0
  while i <= len {
    match self.match_from(chars, i) {
      Some(m) => {
        out.push(m)
        if m.end > i {
          i = m.end
        } else {
          i += 1
        }
      }
      None => i += 1
    }
  }
  out
}
