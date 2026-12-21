/// - **Overlay**: builder-values — SemVer 2.0.0 `SemVer` and comparator-expression `SemVerRange`.

///|
let semver_max_i32 : Int32 = 2147483647

///|
/// Semantic version following SemVer 2.0.0 (`major.minor.patch[-prerelease][+build_meta]`).
#derive(Eq, Hash, @debug.Debug)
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
/// Bump the major component following npm/Effect SemVer semantics: clears prerelease
/// and build metadata, promoting `X.0.0-pre` to `X.0.0` and incrementing `major`
/// otherwise (resetting minor and patch to 0).
pub fn SemVer::bump_major(self : SemVer) -> SemVer {
  if self.minor != 0 || self.patch != 0 || self.prerelease.is_empty() {
    SemVer::make(self.major + 1, 0, 0)
  } else {
    SemVer::make(self.major, 0, 0)
  }
}

///|
/// Bump the minor component following npm/Effect SemVer semantics: clears prerelease
/// and build metadata, promoting `X.Y.0-pre` to `X.Y.0` and incrementing `minor`
/// otherwise (resetting patch to 0).
pub fn SemVer::bump_minor(self : SemVer) -> SemVer {
  if self.patch != 0 || self.prerelease.is_empty() {
    SemVer::make(self.major, self.minor + 1, 0)
  } else {
    SemVer::make(self.major, self.minor, 0)
  }
}

///|
/// Bump the patch component following npm/Effect SemVer semantics: clears prerelease
/// and build metadata, promoting `X.Y.Z-pre` to `X.Y.Z` and incrementing `patch`
/// for non-prerelease versions.
pub fn SemVer::bump_patch(self : SemVer) -> SemVer {
  if self.prerelease.is_empty() {
    SemVer::make(self.major, self.minor, self.patch + 1)
  } else {
    SemVer::make(self.major, self.minor, self.patch)
  }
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
#derive(Eq, Hash, @debug.Debug)
priv enum SemVerComparator {
  Any
  Exact(SemVer)
  Greater(SemVer)
  GreaterEq(SemVer)
  Less(SemVer)
  LessEq(SemVer)
  Caret(SemVer)
  Tilde(SemVer)
  // npm X-range on a partial version: operator (`=`, `>`, `>=`, `<`, `<=`) and the
  // zero to two numeric components given before the first wildcard (`1`, `1.2.x`, `<*`).
  XRange(String, Array[Int32])
  // `^` / `~` on a partial version with one or two components (`^1.2`, `~1`).
  CaretPartial(Array[Int32])
  TildePartial(Array[Int32])
  // npm hyphen range `from - to` whose ends are full or partial versions.
  Hyphen(SemVerRangeEnd, SemVerRangeEnd)
}

///|
/// One end of a hyphen range: a full version or a partial one (`[]` for `*`).
#derive(Eq, Hash, @debug.Debug)
priv enum SemVerRangeEnd {
  Full(SemVer)
  Partial(Array[Int32])
}

///|
/// A single bound produced by node-semver's range desugaring.
priv enum SemVerBoundOp {
  BEq
  BGt
  BGe
  BLt
  BLe
}

///|
fn sv_bound_test(op : SemVerBoundOp, bound : SemVer, v : SemVer) -> Bool {
  let c = v.compare(bound)
  match op {
    BEq => c == 0
    BGt => c > 0
    BGe => c >= 0
    BLt => c < 0
    BLe => c <= 0
  }
}

///|
fn sv_core_of(comps : ArrayView[Int32], prerelease : Array[String]) -> SemVer {
  {
    major: if comps.length() > 0 {
      comps[0]
    } else {
      0
    },
    minor: if comps.length() > 1 {
      comps[1]
    } else {
      0
    },
    patch: if comps.length() > 2 {
      comps[2]
    } else {
      0
    },
    prerelease,
    build_meta: [],
  }
}

///|
/// The first core above every version that the first `precision` components cover;
/// `None` when that component cannot be incremented (no upper bound then).
fn sv_after(comps : ArrayView[Int32], precision : Int32) -> Array[Int32]? {
  let next = comps[:precision].to_owned()
  if next[precision - 1] >= semver_max_i32 {
    return None
  }
  next[precision - 1] = next[precision - 1] + 1
  Some(next)
}

///|
/// node-semver's exclusive upper bound `<X.Y.Z-0` below the first pre-release of a core.
fn sv_below(out : Array[(SemVerBoundOp, SemVer)], core : Array[Int32]?) -> Unit {
  match core {
    Some(c) => out.push((BLt, sv_core_of(c, ["0"])))
    None => ()
  }
}

///|
fn sv_core_components(v : SemVer) -> Array[Int32] {
  [v.major, v.minor, v.patch]
}

///|
fn sv_caret_precision(comps : Array[Int32]) -> Int32 {
  for i, c in comps {
    if c != 0 {
      return i + 1
    }
  }
  comps.length()
}

///|
/// Expand an X-range on a partial version (node-semver `replaceXRange`); `z` is the
/// pre-release a wildcard lower bound carries (`["0"]` with `include_prerelease`).
fn sv_expand_xrange(
  out : Array[(SemVerBoundOp, SemVer)],
  op : String,
  comps : Array[Int32],
  z : Array[String],
) -> Unit {
  let n = comps.length()
  if n == 0 {
    if op == "<" || op == ">" {
      // matches nothing
      out.push((BLt, sv_core_of([0, 0, 0], ["0"])))
    }
    return
  }
  match op {
    ">" =>
      match sv_after(comps, n) {
        Some(next) => out.push((BGe, sv_core_of(next, z)))
        None => out.push((BLt, sv_core_of([0, 0, 0], ["0"])))
      }
    ">=" => out.push((BGe, sv_core_of(comps, z)))
    "<=" => sv_below(out, sv_after(comps, n))
    "<" => out.push((BLt, sv_core_of(comps, ["0"])))
    _ => {
      out.push((BGe, sv_core_of(comps, z)))
      sv_below(out, sv_after(comps, n))
    }
  }
}

///|
/// Desugar a comparator into node-semver bounds (Effect's `SemVerRange` expansion).
/// `z` is the pre-release a wildcard lower bound carries: `["0"]` when pre-releases
/// are included (so `>=1.2` admits `1.2.0-alpha`), and `[]` otherwise.
fn SemVerComparator::bounds(
  self : SemVerComparator,
  out : Array[(SemVerBoundOp, SemVer)],
  z : Array[String],
) -> Unit {
  match self {
    Any => ()
    Exact(v) => out.push((BEq, v))
    Greater(v) => out.push((BGt, v))
    GreaterEq(v) => out.push((BGe, v))
    Less(v) => out.push((BLt, v))
    LessEq(v) => out.push((BLe, v))
    Caret(v) => {
      let comps = sv_core_components(v)
      out.push((BGe, v))
      sv_below(out, sv_after(comps, sv_caret_precision(comps)))
    }
    Tilde(v) => {
      out.push((BGe, v))
      sv_below(out, sv_after(sv_core_components(v), 2))
    }
    XRange(op, comps) => sv_expand_xrange(out, op, comps, z)
    CaretPartial(comps) => {
      out.push((BGe, sv_core_of(comps, z)))
      sv_below(out, sv_after(comps, sv_caret_precision(comps)))
    }
    TildePartial(comps) => {
      out.push((BGe, sv_core_of(comps, z)))
      let precision = if comps.length() < 2 { comps.length() } else { 2 }
      sv_below(out, sv_after(comps, precision))
    }
    Hyphen(from, to) => {
      // Unlike `>=`, a full hyphen lower bound without a pre-release also takes `z`.
      match from {
        Full(v) =>
          if v.prerelease.is_empty() {
            out.push((BGe, sv_core_of(sv_core_components(v), z)))
          } else {
            out.push((BGe, v))
          }
        Partial([]) => ()
        Partial(comps) => out.push((BGe, sv_core_of(comps, z)))
      }
      match to {
        Full(v) => out.push((BLe, v))
        Partial(comps) => sv_expand_xrange(out, "<=", comps, z)
      }
    }
  }
}

///|
/// node-semver clause test: every bound holds, and (unless `include_prerelease`) a
/// pre-release version only matches when some bound carries a pre-release on the same
/// `major.minor.patch`.
fn sv_clause_matches(
  clause : Array[SemVerComparator],
  v : SemVer,
  include_prerelease : Bool,
) -> Bool {
  let z : Array[String] = if include_prerelease { ["0"] } else { [] }
  let bounds : Array[(SemVerBoundOp, SemVer)] = []
  for comp in clause {
    comp.bounds(bounds, z)
  }
  for b in bounds {
    if !sv_bound_test(b.0, b.1, v) {
      return false
    }
  }
  if include_prerelease || !v.is_prerelease() {
    return true
  }
  bounds.iter().any(b => !b.1.prerelease.is_empty() && sv_same_core(b.1, v))
}

///|
fn sv_format_components(comps : Array[Int32]) -> String {
  if comps.is_empty() {
    "*"
  } else {
    comps.map(c => c.to_string()).join(".")
  }
}

///|
fn SemVerRangeEnd::format(self : SemVerRangeEnd) -> String {
  match self {
    Full(v) => v.format()
    Partial(comps) => sv_format_components(comps)
  }
}

///|
fn sv_same_core(a : SemVer, b : SemVer) -> Bool {
  a.major == b.major && a.minor == b.minor && a.patch == b.patch
}

///|
fn SemVerComparator::format(self : SemVerComparator) -> String {
  match self {
    Any => "*"
    Exact(v) => v.format()
    Greater(v) => ">" + v.format()
    GreaterEq(v) => ">=" + v.format()
    Less(v) => "<" + v.format()
    LessEq(v) => "<=" + v.format()
    Caret(v) => "^" + v.format()
    Tilde(v) => "~" + v.format()
    XRange(op, comps) =>
      (if op == "=" { "" } else { op }) + sv_format_components(comps)
    CaretPartial(comps) => "^" + sv_format_components(comps)
    TildePartial(comps) => "~" + sv_format_components(comps)
    Hyphen(from, to) => from.format() + " - " + to.format()
  }
}

///|
/// Semantic version range represented as an OR-disjunction of AND-conjunction comparator clauses.
#derive(Eq, Hash, @debug.Debug)
pub struct SemVerRange {
  priv clauses : Array[Array[SemVerComparator]]
}

///|
/// Construct a `SemVerRange` matching any release (`*`). Like every range, it only matches
/// pre-releases with `include_prerelease=true`.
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
/// Parse an npm partial version (`1`, `1.2`, `1.x`, `1.2.*`, `*`) into the numeric components given before the first wildcard. Returns `None` for
/// malformed input, a component after a wildcard, or three numeric components (a full
/// version, handled by `SemVer::parse`). Pre-release and build suffixes are not allowed.
fn sv_parse_partial(input : String) -> Array[Int32]? {
  let chars : Array[Char] = input.iter().collect()
  let start = 0
  if start >= chars.length() {
    return None
  }
  let parts : Array[String] = []
  let sb = StringBuilder()
  for i in start..<chars.length() {
    let c = chars[i]
    if c == '.' {
      parts.push(sb.to_string())
      sb.reset()
    } else {
      sb.write_char(c)
    }
  }
  parts.push(sb.to_string())
  if parts.length() > 3 {
    return None
  }
  let comps : Array[Int32] = []
  let mut wildcard_seen = false
  for part in parts {
    if part == "x" || part == "X" || part == "*" {
      wildcard_seen = true
      continue
    }
    if wildcard_seen || !sv_is_all_digits(part) {
      return None
    }
    let digits : Array[Char] = part.iter().collect()
    if digits.length() > 1 && digits[0] == '0' {
      return None
    }
    match sv_parse_nonneg_i32(digits, 0, digits.length()) {
      Some(n) => comps.push(n)
      None => return None
    }
  }
  if comps.length() >= 3 {
    return None
  }
  Some(comps)
}

///|
/// Versions inside a range follow the strict SemVer grammar: no `v` prefix and no
/// surrounding whitespace (Effect `SemVerRange.parse`).
fn sv_parse_range_version(tok : String) -> SemVer? {
  Some(semver_parse_strict(tok)) catch {
    _ => None
  }
}

///|
fn sv_parse_range_end(tok : String) -> SemVerRangeEnd? {
  match sv_parse_range_version(tok) {
    Some(v) => Some(Full(v))
    None =>
      match sv_parse_partial(tok) {
        Some(comps) => Some(Partial(comps))
        None => None
      }
  }
}

///|
fn sv_parse_comparator_token(tok : String) -> SemVerComparator? {
  if tok == "*" {
    return Some(Any)
  }
  let chars : Array[Char] = tok.iter().collect()
  let len = chars.length()
  if len == 0 {
    return None
  }
  let (op, skip) = if len >= 2 && chars[0] == '>' && chars[1] == '=' {
    (">=", 2)
  } else if len >= 2 && chars[0] == '<' && chars[1] == '=' {
    ("<=", 2)
  } else {
    match chars[0] {
      '>' => (">", 1)
      '<' => ("<", 1)
      '=' => ("=", 1)
      '^' => ("^", 1)
      '~' => ("~", 1)
      _ => ("", 0)
    }
  }
  let rest = sv_slice_string(chars, skip, len)
  match sv_parse_range_version(rest) {
    Some(v) =>
      Some(
        match op {
          ">=" => GreaterEq(v)
          "<=" => LessEq(v)
          ">" => Greater(v)
          "<" => Less(v)
          "^" => Caret(v)
          "~" => Tilde(v)
          _ => Exact(v)
        },
      )
    None =>
      match sv_parse_partial(rest) {
        None => None
        Some(comps) =>
          Some(
            match op {
              "^" => if comps.is_empty() { Any } else { CaretPartial(comps) }
              "~" => if comps.is_empty() { Any } else { TildePartial(comps) }
              ">" | "<" => XRange(op, comps)
              ">=" | "<=" =>
                if comps.is_empty() {
                  Any
                } else {
                  XRange(op, comps)
                }
              _ => if comps.is_empty() { Any } else { XRange("=", comps) }
            },
          )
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
  if raw_tokens.length() == 3 && raw_tokens[1] == "-" {
    return match
      (sv_parse_range_end(raw_tokens[0]), sv_parse_range_end(raw_tokens[2])) {
      (Some(from), Some(to)) => Some([Hyphen(from, to)])
      _ => None
    }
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
/// whitespace-separated AND comparators, and `||` OR unions, plus node-semver's partial
/// versions / X-ranges (`1`, `1.x`, `1.2.*`, `>=1.2`, `<=1`, `^0.1`, `~1`) and hyphen
/// ranges (`1.2.3 - 2.3.4`, `1.2 - 2`), desugared as node-semver does (e.g. `1.x` is
/// `>=1.0.0 <2.0.0-0`, `<=1.2` is `<1.3.0-0`, `1.2 - 2` is `>=1.2.0 <3.0.0-0`).
///
/// A bare `x` / `X` / `^*` / `>=*` is the same as `*` (`SemVerRange::any`), and an empty or
/// whitespace-only input is read as `*`, as in Effect. Pre-release matching follows
/// node-semver (see `SemVerRange::matches`). Returns `None` for malformed input, including
/// an empty `||` alternative.
pub fn SemVerRange::parse(input : StringView) -> SemVerRange? {
  let chars : Array[Char] = []
  for c in input {
    chars.push(c)
  }
  let len = chars.length()
  if chars.iter().all(sv_is_ws) {
    return Some(SemVerRange::any())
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
///
/// Every comparator expands to bounds as in node-semver: `^1.2.3` is `>=1.2.3 <2.0.0-0`,
/// `~1.2` is `>=1.2.0 <1.3.0-0`, and `<=1.2` is `<1.3.0-0`. A pre-release version only
/// matches a clause that contains a comparator with a pre-release on the same
/// `major.minor.patch`: `^1.2.3-beta.1` matches `1.2.3-beta.2` but not `1.3.0-rc.1`,
/// `>=1.2.3` does not match `1.2.4-beta`, and `*` matches no pre-release. Pass
/// `include_prerelease=true` to disable this rule; wildcard lower bounds are then lowered
/// to admit pre-releases (`>=1.2` admits `1.2.0-alpha`). Alternatives separated by `||`
/// always form a union, so a `*` alternative does not discard pre-releases admitted by
/// another alternative.
pub fn SemVerRange::matches(
  self : SemVerRange,
  version : SemVer,
  include_prerelease~ : Bool = false,
) -> Bool {
  for clause in self.clauses {
    if sv_clause_matches(clause, version, include_prerelease) {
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

///|
/// Error raised for invalid version strings or identifiers, and for component overflow on bumps.
#derive(Eq, @debug.Debug)
pub(all) suberror SemVerError {
  InvalidSemVer(String)
}

///|
pub impl Show for SemVerError with fn output(self, logger) {
  match self {
    InvalidSemVer(message) => logger.write_string(message)
  }
}

///|
pub extend SemVerError with Show::{output, to_string}

///|
/// Names of version changes, matching npm's release types.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum SemVerReleaseType {
  Major
  Premajor
  Minor
  Preminor
  Patch
  Prepatch
  Prerelease
}

///|
pub impl Show for SemVerReleaseType with fn output(self, logger) {
  logger.write_string(
    match self {
      Major => "major"
      Premajor => "premajor"
      Minor => "minor"
      Preminor => "preminor"
      Patch => "patch"
      Prepatch => "prepatch"
      Prerelease => "prerelease"
    },
  )
}

///|
pub extend SemVerReleaseType with Show::{output, to_string}

///|
/// Parse an npm release type name (`"major"`, `"premajor"`, `"minor"`, `"preminor"`,
/// `"patch"`, `"prepatch"`, `"prerelease"`; lowercase).
pub fn SemVerReleaseType::from_string(input : StringView) -> SemVerReleaseType? {
  match input {
    "major" => Some(Major)
    "premajor" => Some(Premajor)
    "minor" => Some(Minor)
    "preminor" => Some(Preminor)
    "patch" => Some(Patch)
    "prepatch" => Some(Prepatch)
    "prerelease" => Some(Prerelease)
    _ => None
  }
}

///|
fn semver_is_identifier(id : String) -> Bool {
  if id.is_empty() {
    return false
  }
  for c in id {
    if !sv_is_ident_char(c) {
      return false
    }
  }
  true
}

///|
fn semver_check_prerelease_identifier(id : String) -> Unit raise SemVerError {
  if !semver_is_identifier(id) {
    raise InvalidSemVer(
      "pre-release identifier must be non-empty [0-9A-Za-z-], received \{id.escape()}",
    )
  }
  if sv_is_all_digits(id) && id.length() > 1 && id.unsafe_get(0) == '0' {
    raise InvalidSemVer(
      "numeric pre-release identifier must be a non-negative integer without leading zeros, received \{id.escape()}",
    )
  }
}

///|
fn semver_check_build_identifier(id : String) -> Unit raise SemVerError {
  if !semver_is_identifier(id) {
    raise InvalidSemVer(
      "build identifier must be non-empty [0-9A-Za-z-], received \{id.escape()}",
    )
  }
}

///|
fn semver_split(chars : ArrayView[Char], separator : Char) -> Array[String] {
  let out : Array[String] = []
  let sb = StringBuilder()
  for c in chars {
    if c == separator {
      out.push(sb.to_string())
      sb.reset()
    } else {
      sb.write_char(c)
    }
  }
  out.push(sb.to_string())
  out
}

///|
fn semver_index_of(chars : ArrayView[Char], target : Char) -> Int32? {
  for i, c in chars {
    if c == target {
      return Some(i)
    }
  }
  None
}

///|
fn semver_parse_component(
  value : String,
  label : String,
) -> Int32 raise SemVerError {
  let chars : Array[Char] = value.iter().collect()
  let well_formed = sv_is_all_digits(value) &&
    !(chars.length() > 1 && chars[0] == '0')
  if !well_formed {
    raise InvalidSemVer(
      "\{label} must be a non-negative integer without leading zeros, received \{value.escape()}",
    )
  }
  match sv_parse_nonneg_i32(chars, 0, chars.length()) {
    Some(n) => n
    None =>
      raise InvalidSemVer(
        "\{label} must fit a 32-bit signed integer, received \{value.escape()}",
      )
  }
}

///|
fn semver_parse_strict(input : String) -> SemVer raise SemVerError {
  let chars : Array[Char] = input.iter().collect()
  let mut rest = chars[:]
  let mut build_meta : Array[String] = []
  if semver_index_of(rest, '+') is Some(plus) {
    build_meta = semver_split(rest[plus + 1:], '.')
    for id in build_meta {
      semver_check_build_identifier(id)
    }
    rest = rest[:plus]
  }
  let mut prerelease : Array[String] = []
  if semver_index_of(rest, '-') is Some(dash) {
    prerelease = semver_split(rest[dash + 1:], '.')
    for id in prerelease {
      semver_check_prerelease_identifier(id)
    }
    rest = rest[:dash]
  }
  let core = semver_split(rest, '.')
  if core.length() != 3 {
    raise InvalidSemVer("expected MAJOR.MINOR.PATCH")
  }
  {
    major: semver_parse_component(core[0], "major"),
    minor: semver_parse_component(core[1], "minor"),
    patch: semver_parse_component(core[2], "patch"),
    prerelease,
    build_meta,
  }
}

///|
/// Parse a strict Semantic Versioning 2.0.0 string, raising a descriptive `SemVerError` for
/// invalid input. The input must match the spec grammar exactly: unlike the lenient
/// `SemVer::parse` no surrounding whitespace and no `v` prefix are accepted.
/// Components must fit a 32-bit signed integer.
pub fn SemVer::from_string(input : StringView) -> SemVer raise SemVerError {
  let text = input.to_owned()
  semver_parse_strict(text) catch {
    InvalidSemVer(message) =>
      raise InvalidSemVer("Invalid SemVer \{text.escape()}: \{message}")
  }
}

///|
/// Return `true` when this version has build metadata. Build metadata does not affect
/// precedence (`compare`), but it is part of structural equality (`==`).
pub fn SemVer::has_build(self : SemVer) -> Bool {
  !self.build_meta.is_empty()
}

///|
/// Return `true` when this version is in initial development (major version `0`).
pub fn SemVer::is_initial_development(self : SemVer) -> Bool {
  self.major == 0
}

///|
/// Return `true` when both versions are structurally equal, including build metadata (same as `==`).
pub fn SemVer::equals(self : SemVer, other : SemVer) -> Bool {
  self == other
}

///|
/// Return `true` when `self` has lower precedence than `other`.
pub fn SemVer::is_less_than(self : SemVer, other : SemVer) -> Bool {
  self.compare(other) < 0
}

///|
/// Return `true` when `self` has lower or equal precedence than `other`.
pub fn SemVer::is_less_than_or_equal_to(self : SemVer, other : SemVer) -> Bool {
  self.compare(other) <= 0
}

///|
/// Return `true` when `self` has higher precedence than `other`.
pub fn SemVer::is_greater_than(self : SemVer, other : SemVer) -> Bool {
  self.compare(other) > 0
}

///|
/// Return `true` when `self` has higher or equal precedence than `other`.
pub fn SemVer::is_greater_than_or_equal_to(
  self : SemVer,
  other : SemVer,
) -> Bool {
  self.compare(other) >= 0
}

///|
/// Return `true` when the precedence of `self` lies in the inclusive range `[minimum, maximum]`.
pub fn SemVer::between(
  self : SemVer,
  minimum~ : SemVer,
  maximum~ : SemVer,
) -> Bool {
  self.compare(minimum) >= 0 && self.compare(maximum) <= 0
}

///|
/// Return the version with lower precedence, preferring `self` on ties.
pub fn SemVer::min(self : SemVer, other : SemVer) -> SemVer {
  if other.compare(self) < 0 {
    other
  } else {
    self
  }
}

///|
/// Return the version with higher precedence, preferring `self` on ties.
pub fn SemVer::max(self : SemVer, other : SemVer) -> SemVer {
  if other.compare(self) > 0 {
    other
  } else {
    self
  }
}

///|
/// Constrain the precedence of this version to the inclusive range `[minimum, maximum]`:
/// returns `minimum` when below it, `maximum` when above it, and `self` otherwise.
pub fn SemVer::clamp(
  self : SemVer,
  minimum~ : SemVer,
  maximum~ : SemVer,
) -> SemVer {
  if self.compare(minimum) < 0 {
    minimum
  } else if self.compare(maximum) > 0 {
    maximum
  } else {
    self
  }
}

///|
/// Replace the pre-release identifiers (an empty view removes them), keeping build metadata.
/// Raises `SemVerError` for identifiers that are empty, contain characters outside
/// `[0-9A-Za-z-]`, or are numeric with leading zeros.
pub fn SemVer::with_prerelease(
  self : SemVer,
  prerelease : ArrayView[String],
) -> SemVer raise SemVerError {
  for id in prerelease {
    semver_check_prerelease_identifier(id)
  }
  { ..self, prerelease: prerelease.to_owned(), }
}

///|
/// Replace the build metadata (an empty view removes it), keeping pre-release identifiers.
/// Raises `SemVerError` for identifiers that are empty or contain characters outside `[0-9A-Za-z-]`.
pub fn SemVer::with_build(
  self : SemVer,
  build : ArrayView[String],
) -> SemVer raise SemVerError {
  for id in build {
    semver_check_build_identifier(id)
  }
  { ..self, build_meta: build.to_owned(), }
}

///|
/// Remove pre-release identifiers and build metadata, keeping `major.minor.patch`.
pub fn SemVer::release(self : SemVer) -> SemVer {
  if self.prerelease.is_empty() && self.build_meta.is_empty() {
    self
  } else {
    { ..self, prerelease: [], build_meta: [], }
  }
}

///|
fn semver_increment(value : Int32, label : String) -> Int32 raise SemVerError {
  if value >= semver_max_i32 {
    raise InvalidSemVer("\{label} cannot be incremented past \{semver_max_i32}")
  }
  value + 1
}

///|
fn semver_start_prerelease(
  identifier : String?,
) -> Array[String] raise SemVerError {
  match identifier {
    None => ["0"]
    Some(id) => {
      semver_check_prerelease_identifier(id)
      [id, "0"]
    }
  }
}

///|
fn semver_increment_decimal(digits : String) -> String {
  let chars : Array[Char] = digits.iter().collect()
  let mut i = chars.length() - 1
  while i >= 0 {
    if chars[i] == '9' {
      chars[i] = '0'
      i -= 1
    } else {
      chars[i] = Int32::unsafe_to_char(chars[i].to_int() + 1)
      return String::from_array(chars)
    }
  }
  "1" + String::from_array(chars)
}

///|
fn semver_next_prerelease(prerelease : Array[String]) -> Array[String] {
  let next = prerelease.copy()
  let mut i = next.length() - 1
  while i >= 0 {
    if sv_is_all_digits(next[i]) {
      next[i] = semver_increment_decimal(next[i])
      return next
    }
    i -= 1
  }
  next.push("0")
  next
}

///|
/// Return the first pre-release of the next major version: increments major, resets minor and
/// patch, and starts the pre-release at `[identifier, 0]` (or `[0]` without an identifier).
/// Build metadata is removed. Raises `SemVerError` for an invalid identifier or on overflow.
pub fn SemVer::bump_premajor(
  self : SemVer,
  identifier? : String,
) -> SemVer raise SemVerError {
  {
    major: semver_increment(self.major, "major"),
    minor: 0,
    patch: 0,
    prerelease: semver_start_prerelease(identifier),
    build_meta: [],
  }
}

///|
/// Return the first pre-release of the next minor version: increments minor, resets patch, and
/// starts the pre-release at `[identifier, 0]` (or `[0]` without an identifier).
/// Build metadata is removed. Raises `SemVerError` for an invalid identifier or on overflow.
pub fn SemVer::bump_preminor(
  self : SemVer,
  identifier? : String,
) -> SemVer raise SemVerError {
  {
    major: self.major,
    minor: semver_increment(self.minor, "minor"),
    patch: 0,
    prerelease: semver_start_prerelease(identifier),
    build_meta: [],
  }
}

///|
/// Return the first pre-release of the next patch version: increments patch and starts the
/// pre-release at `[identifier, 0]` (or `[0]` without an identifier).
/// Build metadata is removed. Raises `SemVerError` for an invalid identifier or on overflow.
pub fn SemVer::bump_prepatch(
  self : SemVer,
  identifier? : String,
) -> SemVer raise SemVerError {
  {
    major: self.major,
    minor: self.minor,
    patch: semver_increment(self.patch, "patch"),
    prerelease: semver_start_prerelease(identifier),
    build_meta: [],
  }
}

///|
/// Return the next pre-release. Build metadata is removed.
///
/// - A release starts the pre-release of the next patch, like `bump_prepatch`.
/// - A pre-release whose first identifier differs from `identifier` restarts at `[identifier, 0]`.
/// - Otherwise the right-most numeric identifier is incremented, or `0` is appended when
///   there is none (`1.0.0-alpha` becomes `1.0.0-alpha.0`).
///
/// Raises `SemVerError` for an invalid identifier or on overflow.
pub fn SemVer::bump_prerelease(
  self : SemVer,
  identifier? : String,
) -> SemVer raise SemVerError {
  if self.prerelease.is_empty() {
    return self.bump_prepatch(identifier?)
  }
  if identifier is Some(id) {
    semver_check_prerelease_identifier(id)
    if self.prerelease[0] != id {
      return { ..self, prerelease: [id, "0"], build_meta: [], }
    }
  }
  {
    ..self,
    prerelease: semver_next_prerelease(self.prerelease),
    build_meta: [],
  }
}

///|
/// Bump a version by release type, for when the release type is data (a CLI argument,
/// configuration, or the result of `SemVer::difference`). `identifier` is only used by the
/// `Pre*` release types. Delegates to `bump_major`, `bump_premajor`, ...
pub fn SemVer::bump(
  self : SemVer,
  release_type : SemVerReleaseType,
  identifier? : String,
) -> SemVer raise SemVerError {
  match release_type {
    Major => {
      if self.minor != 0 || self.patch != 0 || self.prerelease.is_empty() {
        ignore(semver_increment(self.major, "major"))
      }
      self.bump_major()
    }
    Minor => {
      if self.patch != 0 || self.prerelease.is_empty() {
        ignore(semver_increment(self.minor, "minor"))
      }
      self.bump_minor()
    }
    Patch => {
      if self.prerelease.is_empty() {
        ignore(semver_increment(self.patch, "patch"))
      }
      self.bump_patch()
    }
    Premajor => self.bump_premajor(identifier?)
    Preminor => self.bump_preminor(identifier?)
    Prepatch => self.bump_prepatch(identifier?)
    Prerelease => self.bump_prerelease(identifier?)
  }
}

///|
/// Classify the change between two versions by release type (following node-semver's `diff`):
/// the result names the bump leading from the lower to the higher version, with the `Pre*`
/// variants when the higher version is a pre-release. Returns `None` when both versions have
/// the same precedence (build metadata is ignored).
pub fn SemVer::difference(self : SemVer, other : SemVer) -> SemVerReleaseType? {
  let comparison = self.compare(other)
  if comparison == 0 {
    return None
  }
  let (low, high) = if comparison < 0 { (self, other) } else { (other, self) }
  let high_is_prerelease = !high.prerelease.is_empty()
  if !low.prerelease.is_empty() && !high_is_prerelease {
    if low.minor == 0 && low.patch == 0 {
      return Some(Major)
    }
    if sv_same_core(low, high) {
      return Some(if low.patch == 0 { Minor } else { Patch })
    }
  }
  if self.major != other.major {
    return Some(if high_is_prerelease { Premajor } else { Major })
  }
  if self.minor != other.minor {
    return Some(if high_is_prerelease { Preminor } else { Minor })
  }
  if self.patch != other.patch {
    return Some(if high_is_prerelease { Prepatch } else { Patch })
  }
  Some(Prerelease)
}

///|
/// Raise `SemVerError::InvalidSemVer` with the given diagnostic message.
pub fn[A] SemVer::invalid(message : StringView) -> A raise SemVerError {
  raise InvalidSemVer(message.to_owned())
}

///|
/// Run `parse` on `input`, re-raising any `SemVerError` with `label` and `input`
/// context attached.
pub fn[A] SemVer::try_parse(
  label : StringView,
  input : StringView,
  parse : (String) -> A raise SemVerError,
) -> A raise SemVerError {
  let text = input.to_owned()
  parse(text) catch {
    InvalidSemVer(message) =>
      raise InvalidSemVer("Invalid \{label} \{text.escape()}: \{message}")
  }
}

///|
/// Parse a strict non-negative SemVer numeric component without leading zeros.
pub fn SemVer::parse_component(
  value : StringView,
  label : StringView,
) -> Int32 raise SemVerError {
  semver_parse_component(value.to_owned(), label.to_owned())
}

///|
/// Validate a single SemVer 2.0.0 pre-release identifier (non-empty `[0-9A-Za-z-]`,
/// no leading zeros on numeric identifiers) and return it on success.
pub fn SemVer::prerelease_identifier(
  identifier : StringView,
) -> String raise SemVerError {
  let id = identifier.to_owned()
  semver_check_prerelease_identifier(id)
  id
}

///|
/// Return `true` when `self` and `other` share the same `major`, `minor`, and `patch`
/// core version numbers (ignoring pre-release and build metadata).
pub fn SemVer::same_core(self : SemVer, other : SemVer) -> Bool {
  sv_same_core(self, other)
}

///|
/// Compare the precedence-bearing components of `self` and `other` (`major`, `minor`,
/// `patch`, and `prerelease`), ignoring build metadata; returns `-1`, `0`, or `1`.
pub fn SemVer::compare_core(self : SemVer, other : SemVer) -> Int32 {
  let cmp = self.compare(other)
  if cmp < 0 {
    -1
  } else if cmp > 0 {
    1
  } else {
    0
  }
}

///|
/// Construct a `SemVerRange` matching versions with higher precedence than `version` (`>version`).
pub fn SemVerRange::greater_than(version : SemVer) -> SemVerRange {
  { clauses: [[Greater(version)]], }
}

///|
/// Construct a `SemVerRange` matching versions with at least the precedence of `version` (`>=version`).
pub fn SemVerRange::greater_than_or_equal_to(version : SemVer) -> SemVerRange {
  { clauses: [[GreaterEq(version)]], }
}

///|
/// Construct a `SemVerRange` matching versions with lower precedence than `version` (`<version`).
pub fn SemVerRange::less_than(version : SemVer) -> SemVerRange {
  { clauses: [[Less(version)]], }
}

///|
/// Construct a `SemVerRange` matching versions with at most the precedence of `version` (`<=version`).
pub fn SemVerRange::less_than_or_equal_to(version : SemVer) -> SemVerRange {
  { clauses: [[LessEq(version)]], }
}

///|
/// Construct a `SemVerRange` matching versions within inclusive bounds (`>=minimum <=maximum`);
/// it matches the same versions as `SemVer::between`, subject to the pre-release rule of
/// `SemVerRange::matches`.
pub fn SemVerRange::between(
  minimum~ : SemVer,
  maximum~ : SemVer,
) -> SemVerRange {
  { clauses: [[GreaterEq(minimum), LessEq(maximum)]], }
}

///|
fn SemVerRange::semver_select(
  self : SemVerRange,
  versions : ArrayView[SemVer],
  better : Int32,
  include_prerelease : Bool,
) -> SemVer? {
  let mut selected : SemVer? = None
  for version in versions {
    if self.matches(version, include_prerelease~) {
      match selected {
        None => selected = Some(version)
        Some(current) => {
          let cmp = version.compare(current)
          if (better > 0 && cmp > 0) || (better < 0 && cmp < 0) {
            selected = Some(version)
          }
        }
      }
    }
  }
  selected
}

///|
/// Return the version with the highest precedence that this range matches, or `None` when no
/// version matches. When several versions share the highest precedence, the first one wins.
/// `include_prerelease` is passed to `SemVerRange::matches`.
pub fn SemVerRange::max_satisfying(
  self : SemVerRange,
  versions : ArrayView[SemVer],
  include_prerelease~ : Bool = false,
) -> SemVer? {
  self.semver_select(versions, 1, include_prerelease)
}

///|
/// Return the version with the lowest precedence that this range matches, or `None` when no
/// version matches. When several versions share the lowest precedence, the first one wins.
/// `include_prerelease` is passed to `SemVerRange::matches`.
pub fn SemVerRange::min_satisfying(
  self : SemVerRange,
  versions : ArrayView[SemVer],
  include_prerelease~ : Bool = false,
) -> SemVer? {
  self.semver_select(versions, -1, include_prerelease)
}

///|
/// Flexible input accepted by `SemVer::from_input` and `SemVer::from_input_unsafe`.
#derive(Eq, @debug.Debug)
pub(all) enum SemVerInput {
  Version(SemVer)
  Text(String)
  Parts(
    major~ : Int32,
    minor~ : Int32,
    patch~ : Int32,
    prerelease~ : Array[String],
    build_meta~ : Array[String],
  )
}

///|
/// Convert a `SemVerInput` into a `SemVer`, raising `SemVerError` for invalid input.
pub fn SemVer::from_input_unsafe(
  input : SemVerInput,
) -> SemVer raise SemVerError {
  match input {
    Version(v) => v
    Text(s) => SemVer::from_string(s)
    Parts(major~, minor~, patch~, prerelease~, build_meta~) => {
      if major < 0 || minor < 0 || patch < 0 {
        raise InvalidSemVer(
          "SemVer components must be non-negative: \{major}.\{minor}.\{patch}",
        )
      }
      let pre : Array[String] = []
      for id in prerelease {
        semver_check_prerelease_identifier(id)
        pre.push(id)
      }
      let build : Array[String] = []
      for id in build_meta {
        semver_check_build_identifier(id)
        build.push(id)
      }
      { major, minor, patch, prerelease: pre, build_meta: build, }
    }
  }
}

///|
/// Convert a `SemVerInput` into a `SemVer`, returning `None` for invalid input.
pub fn SemVer::from_input(input : SemVerInput) -> SemVer? {
  Some(SemVer::from_input_unsafe(input)) catch {
    _ => None
  }
}

///|
/// Flexible input accepted by `SemVerRange::from_input` and `SemVerRange::from_input_unsafe`.
#derive(Eq, @debug.Debug)
pub(all) enum SemVerRangeInput {
  Range(SemVerRange)
  Text(String)
}

///|
/// Convert a `SemVerRangeInput` into a `SemVerRange`, raising `SemVerError` for invalid input.
pub fn SemVerRange::from_input_unsafe(
  input : SemVerRangeInput,
) -> SemVerRange raise SemVerError {
  match input {
    Range(r) => r
    Text(s) =>
      match SemVerRange::parse(s) {
        Some(r) => r
        None => raise InvalidSemVer("Invalid SemVerRange \{s.escape()}")
      }
  }
}

///|
/// Convert a `SemVerRangeInput` into a `SemVerRange`, returning `None` for invalid input.
pub fn SemVerRange::from_input(input : SemVerRangeInput) -> SemVerRange? {
  Some(SemVerRange::from_input_unsafe(input)) catch {
    _ => None
  }
}
