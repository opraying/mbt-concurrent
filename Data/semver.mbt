/// - **Overlay**: builder-values — SemVer 2.0.0 `SemVer` and comparator-expression `SemVerRange`.

///|
let semver_max_i32 : Int32 = 2147483647

///|
/// Semantic version following SemVer 2.0.0 (`major.minor.patch[-prerelease][+build_meta]`).
#derive(Eq, @debug.Debug)
pub struct SemVer {
  priv major : Int32
  priv minor : Int32
  priv patch : Int32
  priv prerelease : Array[String]
  priv build_meta : Array[String]
}

///|
fn sv_is_ws(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

///|
fn sv_is_digit(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
fn sv_is_ident_char(c : Char) -> Bool {
  (c >= '0' && c <= '9') ||
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  c == '-'
}

///|
fn sv_is_all_digits(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for c in s {
    if !sv_is_digit(c) {
      return false
    }
  }
  true
}

///|
fn sv_parse_nonneg_i32(
  chars : Array[Char],
  start : Int32,
  end : Int32,
) -> Int32? {
  let len = end - start
  if len <= 0 {
    return None
  }
  // SemVer 2.0.0 disallows leading zeros on numeric core components.
  if len > 1 && chars[start] == '0' {
    return None
  }
  let mut acc = 0
  let mut i = start
  while i < end {
    let c = chars[i]
    if !sv_is_digit(c) {
      return None
    }
    let digit = c.to_int() - '0'.to_int()
    if acc > (semver_max_i32 - digit) / 10 {
      return None
    }
    acc = acc * 10 + digit
    i += 1
  }
  Some(acc)
}

///|
fn sv_slice_string(chars : Array[Char], start : Int32, end : Int32) -> String {
  let sb = StringBuilder()
  let mut i = start
  while i < end {
    sb.write_char(chars[i])
    i += 1
  }
  sb.to_string()
}

///|
fn sv_parse_dot_idents(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  reject_numeric_leading_zero : Bool,
) -> Array[String]? {
  if start >= end {
    return None
  }
  let out : Array[String] = []
  let mut seg_start = start
  let mut i = start
  while i <= end {
    if i == end || chars[i] == '.' {
      let seg_len = i - seg_start
      if seg_len <= 0 {
        return None
      }
      let mut all_digits = true
      let mut j = seg_start
      while j < i {
        let c = chars[j]
        if !sv_is_ident_char(c) {
          return None
        }
        if !sv_is_digit(c) {
          all_digits = false
        }
        j += 1
      }
      if reject_numeric_leading_zero &&
        all_digits &&
        seg_len > 1 &&
        chars[seg_start] == '0' {
        return None
      }
      out.push(sv_slice_string(chars, seg_start, i))
      seg_start = i + 1
    }
    i += 1
  }
  Some(out)
}

///|
fn sv_compare_ascii(a : String, b : String) -> Int32 {
  let la = a.length()
  let lb = b.length()
  let min_len = if la < lb { la } else { lb }
  let mut i = 0
  while i < min_len {
    let ca = a.unsafe_get(i)
    let cb = b.unsafe_get(i)
    if ca != cb {
      return if ca < cb { -1 } else { 1 }
    }
    i += 1
  }
  la.compare(lb)
}

///|
fn sv_compare_numeric_strings(a : String, b : String) -> Int32 {
  let la = a.length()
  let lb = b.length()
  if la != lb {
    return if la < lb { -1 } else { 1 }
  }
  sv_compare_ascii(a, b)
}

///|
fn sv_compare_prerelease_ident(a : String, b : String) -> Int32 {
  let a_num = sv_is_all_digits(a)
  let b_num = sv_is_all_digits(b)
  if a_num && b_num {
    sv_compare_numeric_strings(a, b)
  } else if a_num {
    -1
  } else if b_num {
    1
  } else {
    sv_compare_ascii(a, b)
  }
}

///|
/// Construct a `SemVer` from `major`, `minor`, `patch` (clamping negatives to `0`)
/// and optional `prerelease` and `build_meta` identifier sequences.
pub fn SemVer::make(
  major : Int32,
  minor : Int32,
  patch : Int32,
  prerelease~ : ArrayView[String] = [][:],
  build_meta~ : ArrayView[String] = [][:],
) -> SemVer {
  let pre : Array[String] = Array(capacity=prerelease.length())
  for id in prerelease {
    pre.push(id)
  }
  let meta : Array[String] = Array(capacity=build_meta.length())
  for id in build_meta {
    meta.push(id)
  }
  {
    major: if major < 0 {
      0
    } else {
      major
    },
    minor: if minor < 0 {
      0
    } else {
      minor
    },
    patch: if patch < 0 {
      0
    } else {
      patch
    },
    prerelease: pre,
    build_meta: meta,
  }
}

///|
/// Parse a SemVer 2.0.0 string with optional leading `v`/`V`, `-prerelease`, and `+build_meta`.
/// Returns `None` on negative, malformed, or invalid tokens.
pub fn SemVer::parse(input : StringView) -> SemVer? {
  let chars : Array[Char] = []
  for c in input {
    chars.push(c)
  }
  let mut start = 0
  let mut end = chars.length()
  while start < end && sv_is_ws(chars[start]) {
    start += 1
  }
  while end > start && sv_is_ws(chars[end - 1]) {
    end -= 1
  }
  if start >= end {
    return None
  }
  if chars[start] == 'v' || chars[start] == 'V' {
    start += 1
  }
  if start >= end {
    return None
  }
  // Split off optional +build_meta first.
  let mut plus_pos = -1
  let mut i = start
  while i < end {
    if chars[i] == '+' {
      plus_pos = i
      break
    }
    i += 1
  }
  let before_plus = if plus_pos >= 0 { plus_pos } else { end }
  let build_meta : Array[String] = if plus_pos >= 0 {
    match sv_parse_dot_idents(chars, plus_pos + 1, end, false) {
      Some(ids) => ids
      None => return None
    }
  } else {
    []
  }
  // Split off optional -prerelease before +build_meta.
  let mut dash_pos = -1
  let mut j = start
  while j < before_plus {
    if chars[j] == '-' {
      dash_pos = j
      break
    }
    j += 1
  }
  let core_end = if dash_pos >= 0 { dash_pos } else { before_plus }
  let prerelease : Array[String] = if dash_pos >= 0 {
    match sv_parse_dot_idents(chars, dash_pos + 1, before_plus, true) {
      Some(ids) => ids
      None => return None
    }
  } else {
    []
  }
  // Parse major.minor.patch strictly as 3 dot-separated numeric parts.
  let mut dot1 = -1
  let mut dot2 = -1
  let mut k = start
  while k < core_end {
    if chars[k] == '.' {
      if dot1 < 0 {
        dot1 = k
      } else if dot2 < 0 {
        dot2 = k
      } else {
        return None
      }
    }
    k += 1
  }
  if dot1 < 0 || dot2 < 0 {
    return None
  }
  let major = match sv_parse_nonneg_i32(chars, start, dot1) {
    Some(v) => v
    None => return None
  }
  let minor = match sv_parse_nonneg_i32(chars, dot1 + 1, dot2) {
    Some(v) => v
    None => return None
  }
  let patch = match sv_parse_nonneg_i32(chars, dot2 + 1, core_end) {
    Some(v) => v
    None => return None
  }
  Some({ major, minor, patch, prerelease, build_meta, })
}

///|
/// Return the major version component.
pub fn SemVer::major(self : SemVer) -> Int32 {
  self.major
}

///|
/// Return the minor version component.
pub fn SemVer::minor(self : SemVer) -> Int32 {
  self.minor
}

///|
/// Return the patch version component.
pub fn SemVer::patch(self : SemVer) -> Int32 {
  self.patch
}

///|
/// Return a copy of the prerelease identifiers.
pub fn SemVer::prerelease(self : SemVer) -> Array[String] {
  self.prerelease.copy()
}

///|
/// Return a copy of the build metadata identifiers.
pub fn SemVer::build_meta(self : SemVer) -> Array[String] {
  self.build_meta.copy()
}

///|
/// Return `true` when this version has one or more prerelease identifiers.
pub fn SemVer::is_prerelease(self : SemVer) -> Bool {
  !self.prerelease.is_empty()
}

///|
/// Increment the major component and reset minor, patch, prerelease, and build metadata.
pub fn SemVer::bump_major(self : SemVer) -> SemVer {
  SemVer::make(self.major + 1, 0, 0)
}

///|
/// Increment the minor component and reset patch, prerelease, and build metadata.
pub fn SemVer::bump_minor(self : SemVer) -> SemVer {
  SemVer::make(self.major, self.minor + 1, 0)
}

///|
/// Increment the patch component and clear prerelease and build metadata.
pub fn SemVer::bump_patch(self : SemVer) -> SemVer {
  SemVer::make(self.major, self.minor, self.patch + 1)
}

///|
/// Format this version in canonical SemVer 2.0.0 form (`major.minor.patch[-pre][+build]`).
pub fn SemVer::format(self : SemVer) -> String {
  let sb = StringBuilder()
  sb.write_string("\{self.major}.\{self.minor}.\{self.patch}")
  if !self.prerelease.is_empty() {
    sb.write_char('-')
    let mut i = 0
    while i < self.prerelease.length() {
      if i > 0 {
        sb.write_char('.')
      }
      sb.write_string(self.prerelease[i])
      i += 1
    }
  }
  if !self.build_meta.is_empty() {
    sb.write_char('+')
    let mut i = 0
    while i < self.build_meta.length() {
      if i > 0 {
        sb.write_char('.')
      }
      sb.write_string(self.build_meta[i])
      i += 1
    }
  }
  sb.to_string()
}

///|
pub impl Compare for SemVer with fn compare(self, other) {
  if self.major != other.major {
    return self.major.compare(other.major)
  }
  if self.minor != other.minor {
    return self.minor.compare(other.minor)
  }
  if self.patch != other.patch {
    return self.patch.compare(other.patch)
  }
  let a_pre = self.prerelease
  let b_pre = other.prerelease
  if a_pre.is_empty() && b_pre.is_empty() {
    return 0
  }
  if a_pre.is_empty() {
    return 1
  }
  if b_pre.is_empty() {
    return -1
  }
  let min_len = if a_pre.length() < b_pre.length() {
    a_pre.length()
  } else {
    b_pre.length()
  }
  let mut i = 0
  while i < min_len {
    let cmp = sv_compare_prerelease_ident(a_pre[i], b_pre[i])
    if cmp != 0 {
      return cmp
    }
    i += 1
  }
  a_pre.length().compare(b_pre.length())
}

///|
pub extend SemVer with Compare::{compare}

///|
pub impl Show for SemVer with fn output(self, logger) {
  logger.write_string(self.format())
}

///|
pub extend SemVer with Show::{output, to_string}

///|
#derive(Eq, @debug.Debug)
priv enum SemVerComparator {
  Any
  Exact(SemVer)
  Greater(SemVer)
  GreaterEq(SemVer)
  Less(SemVer)
  LessEq(SemVer)
  Caret(SemVer)
  Tilde(SemVer)
}

///|
fn sv_tuple_lt(a : (Int32, Int32, Int32), b : (Int32, Int32, Int32)) -> Bool {
  if a.0 != b.0 {
    return a.0 < b.0
  }
  if a.1 != b.1 {
    return a.1 < b.1
  }
  a.2 < b.2
}

///|
fn sv_same_core(a : SemVer, b : SemVer) -> Bool {
  a.major == b.major && a.minor == b.minor && a.patch == b.patch
}

///|
fn SemVerComparator::matches(self : SemVerComparator, v : SemVer) -> Bool {
  match self {
    Any => true
    Exact(target) => v.compare(target) == 0
    Greater(target) => v.compare(target) > 0
    GreaterEq(target) => v.compare(target) >= 0
    Less(target) => v.compare(target) < 0
    LessEq(target) => v.compare(target) <= 0
    Caret(base) => {
      if v.compare(base) < 0 {
        return false
      }
      if v.is_prerelease() && !sv_same_core(v, base) {
        return false
      }
      let upper = if base.major > 0 {
        (base.major + 1, 0, 0)
      } else if base.minor > 0 {
        (0, base.minor + 1, 0)
      } else {
        (0, 0, base.patch + 1)
      }
      sv_tuple_lt((v.major, v.minor, v.patch), upper)
    }
    Tilde(base) => {
      if v.compare(base) < 0 {
        return false
      }
      if v.is_prerelease() && !sv_same_core(v, base) {
        return false
      }
      v.major == base.major && v.minor == base.minor
    }
  }
}

///|
fn SemVerComparator::format(self : SemVerComparator) -> String {
  match self {
    Any => "*"
    Exact(v) => "=" + v.format()
    Greater(v) => ">" + v.format()
    GreaterEq(v) => ">=" + v.format()
    Less(v) => "<" + v.format()
    LessEq(v) => "<=" + v.format()
    Caret(v) => "^" + v.format()
    Tilde(v) => "~" + v.format()
  }
}

///|
/// Semantic version range represented as an OR-disjunction of AND-conjunction comparator clauses.
#derive(Eq, @debug.Debug)
pub struct SemVerRange {
  priv clauses : Array[Array[SemVerComparator]]
}

///|
/// Construct a `SemVerRange` matching any version (`*`).
pub fn SemVerRange::any() -> SemVerRange {
  { clauses: [[Any]], }
}

///|
/// Construct a `SemVerRange` matching versions with the exact same precedence as `version` (`=version`).
pub fn SemVerRange::exact(version : SemVer) -> SemVerRange {
  { clauses: [[Exact(version)]], }
}

///|
/// Construct a caret `SemVerRange` (`^version`) allowing compatible updates under the leftmost non-zero component.
pub fn SemVerRange::caret(version : SemVer) -> SemVerRange {
  { clauses: [[Caret(version)]], }
}

///|
/// Construct a tilde `SemVerRange` (`~version`) allowing patch-level updates within the same major and minor version.
pub fn SemVerRange::tilde(version : SemVer) -> SemVerRange {
  { clauses: [[Tilde(version)]], }
}

///|
fn sv_is_bare_op(tok : String) -> Bool {
  tok == "=" ||
  tok == "^" ||
  tok == "~" ||
  tok == ">=" ||
  tok == "<=" ||
  tok == ">" ||
  tok == "<"
}

///|
fn sv_parse_comparator_token(tok : String) -> SemVerComparator? {
  if tok == "*" {
    return Some(Any)
  }
  let chars : Array[Char] = []
  for c in tok {
    chars.push(c)
  }
  let len = chars.length()
  if len == 0 {
    return None
  }
  if len >= 2 && chars[0] == '>' && chars[1] == '=' {
    let rest = sv_slice_string(chars, 2, len)
    return match SemVer::parse(rest) {
      Some(v) => Some(GreaterEq(v))
      None => None
    }
  }
  if len >= 2 && chars[0] == '<' && chars[1] == '=' {
    let rest = sv_slice_string(chars, 2, len)
    return match SemVer::parse(rest) {
      Some(v) => Some(LessEq(v))
      None => None
    }
  }
  match chars[0] {
    '>' =>
      match SemVer::parse(sv_slice_string(chars, 1, len)) {
        Some(v) => Some(Greater(v))
        None => None
      }
    '<' =>
      match SemVer::parse(sv_slice_string(chars, 1, len)) {
        Some(v) => Some(Less(v))
        None => None
      }
    '=' =>
      match SemVer::parse(sv_slice_string(chars, 1, len)) {
        Some(v) => Some(Exact(v))
        None => None
      }
    '^' =>
      match SemVer::parse(sv_slice_string(chars, 1, len)) {
        Some(v) => Some(Caret(v))
        None => None
      }
    '~' =>
      match SemVer::parse(sv_slice_string(chars, 1, len)) {
        Some(v) => Some(Tilde(v))
        None => None
      }
    _ =>
      match SemVer::parse(tok) {
        Some(v) => Some(Exact(v))
        None => None
      }
  }
}

///|
fn sv_parse_clause(
  chars : Array[Char],
  start : Int32,
  end : Int32,
) -> Array[SemVerComparator]? {
  let raw_tokens : Array[String] = []
  let mut i = start
  while i < end {
    while i < end && sv_is_ws(chars[i]) {
      i += 1
    }
    if i >= end {
      break
    }
    let tok_start = i
    while i < end && !sv_is_ws(chars[i]) {
      i += 1
    }
    raw_tokens.push(sv_slice_string(chars, tok_start, i))
  }
  if raw_tokens.is_empty() {
    return None
  }
  let comps : Array[SemVerComparator] = []
  let mut t = 0
  while t < raw_tokens.length() {
    let tok = raw_tokens[t]
    let combined = if sv_is_bare_op(tok) {
      if t + 1 >= raw_tokens.length() {
        return None
      }
      t += 1
      tok + raw_tokens[t]
    } else {
      tok
    }
    match sv_parse_comparator_token(combined) {
      Some(comp) => comps.push(comp)
      None => return None
    }
    t += 1
  }
  Some(comps)
}

///|
/// Parse a SemVer range expression supporting `*`, `=`, `^`, `~`, `>=`, `<=`, `>`, `<`,
/// whitespace-separated AND comparators, and `||` OR unions.
pub fn SemVerRange::parse(input : StringView) -> SemVerRange? {
  let chars : Array[Char] = []
  for c in input {
    chars.push(c)
  }
  let len = chars.length()
  if len == 0 {
    return None
  }
  let clauses : Array[Array[SemVerComparator]] = []
  let mut clause_start = 0
  let mut i = 0
  while i < len {
    if chars[i] == '|' && i + 1 < len && chars[i + 1] == '|' {
      match sv_parse_clause(chars, clause_start, i) {
        Some(clause) => clauses.push(clause)
        None => return None
      }
      i += 2
      clause_start = i
    } else {
      i += 1
    }
  }
  match sv_parse_clause(chars, clause_start, len) {
    Some(clause) => clauses.push(clause)
    None => return None
  }
  Some({ clauses, })
}

///|
/// Return `true` when `version` satisfies at least one OR clause of this `SemVerRange`.
pub fn SemVerRange::matches(self : SemVerRange, version : SemVer) -> Bool {
  for clause in self.clauses {
    let mut all_ok = true
    for comp in clause {
      if !comp.matches(version) {
        all_ok = false
        break
      }
    }
    if all_ok {
      return true
    }
  }
  false
}

///|
/// Format this `SemVerRange` back into a canonical range expression string.
pub fn SemVerRange::format(self : SemVerRange) -> String {
  let sb = StringBuilder()
  let mut ci = 0
  while ci < self.clauses.length() {
    if ci > 0 {
      sb.write_string(" || ")
    }
    let clause = self.clauses[ci]
    let mut j = 0
    while j < clause.length() {
      if j > 0 {
        sb.write_char(' ')
      }
      sb.write_string(clause[j].format())
      j += 1
    }
    ci += 1
  }
  sb.to_string()
}

///|
pub impl Show for SemVerRange with fn output(self, logger) {
  logger.write_string(self.format())
}

///|
pub extend SemVerRange with Show::{output, to_string}
