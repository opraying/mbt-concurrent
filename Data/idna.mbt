/// - **Overlay**: pure-data — UTS #46 processing shared by Net domain names and Http Url hosts: RFC 3492 Punycode, the full Unicode 17 IDNA mapping, NFC normalisation, CheckJoiners and CheckBidi over the tables in idna_data.mbt.

///|
/// Reads the unsigned base-64 VLQ values of an idna_data.mbt table
/// (newlines between digits are skipped).
priv struct VlqReader {
  data : String
  mut pos : Int32
}

///|
fn VlqReader::has_next(self : VlqReader) -> Bool {
  // the multi-line literals put a newline between their lines
  while self.pos < self.data.length() && self.data.at(self.pos) == '\n' {
    self.pos += 1
  }
  self.pos < self.data.length()
}

///|
fn VlqReader::next(self : VlqReader) -> Int32 {
  let mut value = 0
  let mut shift = 0
  while self.pos < self.data.length() {
    let c = self.data.at(self.pos).to_int()
    self.pos += 1
    if c == '\n'.to_int() {
      continue
    }
    let digit = if c >= 'A'.to_int() && c <= 'Z'.to_int() {
      c - 'A'.to_int()
    } else if c >= 'a'.to_int() && c <= 'z'.to_int() {
      c - 'a'.to_int() + 26
    } else if c >= '0'.to_int() && c <= '9'.to_int() {
      c - '0'.to_int() + 52
    } else if c == '+'.to_int() {
      62
    } else {
      63
    }
    value = value | ((digit & 31) << shift)
    shift += 5
    if (digit & 32) == 0 {
      break
    }
  }
  value
}

///|
/// The next zigzag-encoded signed value.
fn VlqReader::next_signed(self : VlqReader) -> Int32 {
  let z = self.next()
  if (z & 1) == 0 {
    z >> 1
  } else {
    -((z + 1) >> 1)
  }
}

///|
/// A property over all code points as sorted range starts with their values.
priv struct UnicodeRanges {
  starts : Array[Int32]
  values : Array[Int32]
}

///|
fn UnicodeRanges::decode(data : String) -> UnicodeRanges {
  let reader = { data, pos: 0, }
  let starts = []
  let values = []
  let mut start = 0
  while reader.has_next() {
    let len = reader.next()
    starts.push(start)
    values.push(reader.next())
    start += len
  }
  { starts, values, }
}

///|
/// Index of the range holding cp (binary search).
fn range_index(starts : Array[Int32], cp : Int32) -> Int32 {
  let mut lo = 0
  let mut hi = starts.length() - 1
  while lo < hi {
    let mid = (lo + hi + 1) / 2
    if starts[mid] <= cp {
      lo = mid
    } else {
      hi = mid - 1
    }
  }
  lo
}

///|
fn UnicodeRanges::get(self : UnicodeRanges, cp : Int32) -> Int32 {
  self.values[range_index(self.starts, cp)]
}

///|
/// UTS #46 status of a mapping range.
priv enum IdnaStatus {
  Valid
  Ignored
  Mapped
  Disallowed
}

///|
priv struct IdnaTables {
  map_starts : Array[Int32]
  map_status : Array[IdnaStatus]
  map_offset : Array[Int32]
  map_length : Array[Int32]
  map_pool : Array[Int32]
  /// canonical decomposition: one or two code points (second -1)
  decomposition : Map[Int32, (Int32, Int32)]
  /// primary composites keyed by (first << 21) | second
  composition : Map[Int64, Int32]
  ccc : UnicodeRanges
  mark : UnicodeRanges
  bidi : UnicodeRanges
  joining : UnicodeRanges
}

///|
fn IdnaTables::decode() -> IdnaTables {
  let map_starts = []
  let map_status = []
  let map_offset = []
  let map_length = []
  let map_pool = []
  let reader = { data: idna_mapping_data, pos: 0, }
  let mut start = 0
  while reader.has_next() {
    let len = reader.next()
    let status = match reader.next() {
      0 => IdnaStatus::Valid
      1 => Ignored
      2 => Mapped
      _ => Disallowed
    }
    map_starts.push(start)
    map_status.push(status)
    map_offset.push(map_pool.length())
    if status is Mapped {
      let count = reader.next()
      let mut prev = start
      for _ in 0..<count {
        prev = prev + reader.next_signed()
        map_pool.push(prev)
      }
      map_length.push(count)
    } else {
      map_length.push(0)
    }
    start += len
  }
  let decomposition = Map([], capacity=2100)
  let composition = Map([], capacity=1000)
  let reader = { data: idna_decomposition_data, pos: 0, }
  let mut cp = 0
  while reader.has_next() {
    cp += reader.next()
    let flags = reader.next()
    let first = cp + reader.next_signed()
    if flags >> 1 == 0 {
      decomposition[cp] = (first, -1)
    } else {
      let second = cp + reader.next_signed()
      decomposition[cp] = (first, second)
      if (flags & 1) == 0 {
        composition[composition_key(first, second)] = cp
      }
    }
  }
  {
    map_starts,
    map_status,
    map_offset,
    map_length,
    map_pool,
    decomposition,
    composition,
    ccc: UnicodeRanges::decode(idna_ccc_data),
    mark: UnicodeRanges::decode(idna_mark_data),
    bidi: UnicodeRanges::decode(idna_bidi_data),
    joining: UnicodeRanges::decode(idna_joining_data),
  }
}

///|
fn composition_key(first : Int32, second : Int32) -> Int64 {
  (first.to_int64() << 21) | second.to_int64()
}

///|
/// Decoded on first use (only non-ASCII or "xn--" domains need them).
let idna_tables : @lazy.Lazy[IdnaTables] = @lazy.Lazy(IdnaTables::decode)

///|
/// Hangul syllable algorithm constants (Unicode section 3.12).
const HANGUL_S_BASE = 0xAC00

///|
const HANGUL_L_BASE = 0x1100

///|
const HANGUL_V_BASE = 0x1161

///|
const HANGUL_T_BASE = 0x11A7

///|
const HANGUL_T_COUNT = 28

///|
const HANGUL_N_COUNT = 588

///|
const HANGUL_S_COUNT = 11172

///|
fn IdnaTables::decompose_into(
  self : IdnaTables,
  cp : Int32,
  out : Array[Int32],
) -> Unit {
  let s = cp - HANGUL_S_BASE
  if s >= 0 && s < HANGUL_S_COUNT {
    out.push(HANGUL_L_BASE + s / HANGUL_N_COUNT)
    out.push(HANGUL_V_BASE + s % HANGUL_N_COUNT / HANGUL_T_COUNT)
    if s % HANGUL_T_COUNT != 0 {
      out.push(HANGUL_T_BASE + s % HANGUL_T_COUNT)
    }
    return
  }
  match self.decomposition.get(cp) {
    Some((first, second)) => {
      self.decompose_into(first, out)
      if second >= 0 {
        self.decompose_into(second, out)
      }
    }
    None => out.push(cp)
  }
}

///|
fn IdnaTables::compose_pair(self : IdnaTables, a : Int32, b : Int32) -> Int32? {
  let l = a - HANGUL_L_BASE
  if l >= 0 && l < 19 {
    let v = b - HANGUL_V_BASE
    if v >= 0 && v < 21 {
      return Some(HANGUL_S_BASE + (l * 21 + v) * HANGUL_T_COUNT)
    }
    return None
  }
  let s = a - HANGUL_S_BASE
  if s >= 0 && s < HANGUL_S_COUNT && s % HANGUL_T_COUNT == 0 {
    let t = b - HANGUL_T_BASE
    if t > 0 && t < HANGUL_T_COUNT {
      return Some(a + t)
    }
    return None
  }
  self.composition.get(composition_key(a, b))
}

///|
/// Unicode Normalization Form C (canonical decomposition, canonical
/// ordering, canonical composition).
fn IdnaTables::nfc(self : IdnaTables, input : ArrayView[Int32]) -> Array[Int32] {
  let d = []
  for cp in input {
    self.decompose_into(cp, d)
  }
  // canonical ordering: stable sort of each run of non-starters by class
  for i in 1..<d.length() {
    let c = self.ccc.get(d[i])
    if c == 0 {
      continue
    }
    let mut j = i
    while j > 0 {
      let prev = self.ccc.get(d[j - 1])
      if prev <= c {
        break
      }
      let tmp = d[j - 1]
      d[j - 1] = d[j]
      d[j] = tmp
      j -= 1
    }
  }
  // canonical composition
  if d.length() == 0 {
    return d
  }
  let out = []
  let mut starter_index = -1
  let mut last_class = -1
  for cp in d {
    let c = self.ccc.get(cp)
    if starter_index >= 0 && (last_class < c || (last_class == 0 && c == 0)) {
      // last_class == 0 means cp directly follows the starter
      if (last_class < c || out.length() - 1 == starter_index) &&
        self.compose_pair(out[starter_index], cp) is Some(composite) {
        out[starter_index] = composite
        continue
      }
    }
    if c == 0 {
      starter_index = out.length()
    }
    last_class = c
    out.push(cp)
  }
  out
}

///|
/// Bidi_Class values of the table (see idna_bidi_data).
const BIDI_L = 0

///|
const BIDI_R = 1

///|
const BIDI_AL = 2

///|
const BIDI_AN = 3

///|
const BIDI_EN = 4

///|
const BIDI_NSM = 10

///|
/// Classes allowed in an RTL label (RFC 5893 rule 2): R AL AN EN ES CS ET ON
/// BN NSM.
fn bidi_rtl_allowed(c : Int32) -> Bool {
  c >= BIDI_R && c <= BIDI_NSM
}

///|
/// Classes allowed in an LTR label (RFC 5893 rule 5): L EN ES CS ET ON BN NSM.
fn bidi_ltr_allowed(c : Int32) -> Bool {
  c == BIDI_L || (c >= BIDI_EN && c <= BIDI_NSM)
}

///|
/// RFC 5893 section 2 (the Bidi Rule) for one non-empty label.
fn IdnaTables::bidi_rule(self : IdnaTables, label : ArrayView[Int32]) -> Bool {
  let classes = label.map(cp => self.bidi.get(cp))
  let first = classes[0]
  // the last class that is not NSM
  let mut last = classes.length() - 1
  while last > 0 && classes[last] == BIDI_NSM {
    last -= 1
  }
  let last_class = classes[last]
  if first == BIDI_R || first == BIDI_AL {
    let mut has_en = false
    let mut has_an = false
    for c in classes {
      if !bidi_rtl_allowed(c) {
        return false
      }
      has_en = has_en || c == BIDI_EN
      has_an = has_an || c == BIDI_AN
    }
    !(has_en && has_an) &&
    (
      last_class == BIDI_R ||
      last_class == BIDI_AL ||
      last_class == BIDI_EN ||
      last_class == BIDI_AN
    )
  } else if first == BIDI_L {
    classes.iter().all(bidi_ltr_allowed) &&
    (last_class == BIDI_L || last_class == BIDI_EN)
  } else {
    false
  }
}

///|
/// Joining_Type values of the table (see idna_joining_data).
const JOINING_L = 1

///|
const JOINING_D = 2

///|
const JOINING_R = 3

///|
const JOINING_T = 4

///|
/// RFC 5892 Appendix A.1 and A.2 (CONTEXTJ) for the joiner at label[i].
fn IdnaTables::joiner_allowed(
  self : IdnaTables,
  label : ArrayView[Int32],
  i : Int32,
) -> Bool {
  if i > 0 && self.ccc.get(label[i - 1]) == 9 {
    return true
  }
  if label[i] == 0x200D {
    return false
  }
  // ZWNJ: (L|D) T* ZWNJ T* (R|D)
  let mut j = i - 1
  while j >= 0 && self.joining.get(label[j]) == JOINING_T {
    j -= 1
  }
  if j < 0 {
    return false
  }
  let before = self.joining.get(label[j])
  if before != JOINING_L && before != JOINING_D {
    return false
  }
  let mut k = i + 1
  while k < label.length() && self.joining.get(label[k]) == JOINING_T {
    k += 1
  }
  if k >= label.length() {
    return false
  }
  let after = self.joining.get(label[k])
  after == JOINING_R || after == JOINING_D
}

///|
fn IdnaTables::status(self : IdnaTables, cp : Int32) -> IdnaStatus {
  self.map_status[range_index(self.map_starts, cp)]
}

///|
/// UTS #46 section 4.1 validity criteria for a non-empty label, as the
/// WHATWG URL standard sets them (CheckHyphens off, CheckJoiners on,
/// non-transitional; CheckBidi is applied by the caller).
fn IdnaTables::valid_label(self : IdnaTables, label : ArrayView[Int32]) -> Bool {
  if label.length() >= 4 &&
    label[0] == 'x'.to_int() &&
    label[1] == 'n'.to_int() &&
    label[2] == '-'.to_int() &&
    label[3] == '-'.to_int() {
    return false
  }
  if self.mark.get(label[0]) == 1 {
    return false
  }
  for i, cp in label {
    if cp == '.'.to_int() || !(self.status(cp) is IdnaStatus::Valid) {
      return false
    }
    if (cp == 0x200C || cp == 0x200D) && !self.joiner_allowed(label, i) {
      return false
    }
  }
  true
}

///|
fn ints_to_string(cps : ArrayView[Int32]) -> String {
  let sb = StringBuilder()
  for cp in cps {
    sb.write_char(cp.unsafe_to_char())
  }
  sb.to_string()
}

///|
/// UTS #46 ToASCII over Unicode 17.0 data, the processing shared by
/// `@Http.domain_to_ascii` (Url hosts) and `@Net.DomainName`:
/// non-transitional, CheckJoiners on, CheckHyphens, UseSTD3ASCIIRules and
/// VerifyDnsLength off (callers add their own host-name rules).
///
/// - Every code point is mapped by the full UTS #46 table (ignored ones are
///   dropped; ß, ς, ZWJ and ZWNJ are kept; "。", "．" and "｡" map to "."),
///   the result is normalised to NFC and split into labels at ".". Empty
///   labels are kept ("a..b" stays "a..b", a trailing "." stays).
/// - A label starting with "xn--" must be ASCII and decode
///   (`punycode_decode`) to a non-ASCII label that is NFC and passes the
///   criteria below; it is kept as is. Other non-ASCII labels pass the
///   criteria and are encoded with `punycode_encode` behind "xn--".
/// - Validity: a label must not start with "xn--" (after decoding) or a
///   combining mark, every code point must be valid, and ZWNJ/ZWJ must
///   satisfy RFC 5892 CONTEXTJ.
/// - Bidi: a label holding R, AL or AN code points must satisfy the RFC
///   5893 Bidi Rule (as Node/ada do); with `check_bidi=true`, every label
///   of such a domain must (UTS #46 CheckBidi, as IdnaTestV2 expects).
///
/// None when a code point is disallowed or a label fails. There is no
/// ASCII shortcut: "XN--ZCA.Example" is verified and becomes
/// "xn--zca.example"; "Bücher.DE" becomes "xn--bcher-kva.de".
pub fn idna_to_ascii(
  domain : StringView,
  check_bidi~ : Bool = false,
) -> String? {
  let t = idna_tables.force()
  let mapped = []
  for c in domain {
    let cp = c.to_int()
    let i = range_index(t.map_starts, cp)
    match t.map_status[i] {
      IdnaStatus::Valid => mapped.push(cp)
      Ignored => ()
      Mapped =>
        for k in 0..<t.map_length[i] {
          mapped.push(t.map_pool[t.map_offset[i] + k])
        }
      Disallowed => return None
    }
  }
  let normalized = t.nfc(mapped[:])
  // split into labels; keep the Unicode form of each for the Bidi check
  let labels : Array[Array[Int32]] = [[]]
  for cp in normalized {
    if cp == '.'.to_int() {
      labels.push([])
    } else {
      labels[labels.length() - 1].push(cp)
    }
  }
  let out : Array[String] = []
  let unicode_labels : Array[Array[Int32]] = []
  for label in labels {
    let text = ints_to_string(label[:])
    if text.has_prefix("xn--") {
      if label.iter().any(cp => cp >= 0x80) {
        return None
      }
      guard punycode_decode(text[4:].to_owned()) is Some(decoded) else {
        return None
      }
      let cps = decoded.iter().map(c => c.to_int()).to_array()
      if cps.iter().all(cp => cp < 0x80) ||
        t.nfc(cps[:]) != cps ||
        !t.valid_label(cps[:]) {
        return None
      }
      unicode_labels.push(cps)
      out.push(text)
    } else {
      if label.length() > 0 && !t.valid_label(label[:]) {
        return None
      }
      unicode_labels.push(label)
      if label.iter().any(cp => cp >= 0x80) {
        guard punycode_encode(text) is Some(encoded) else { return None }
        out.push("xn--" + encoded)
      } else {
        out.push(text)
      }
    }
  }
  // CheckBidi. UTS #46 checks every label of a Bidi domain name (one where
  // some label has R, AL or AN); Node (ada) only checks the labels that
  // themselves hold R, AL or AN.
  let has_rtl = (label : Array[Int32]) => {
    label
    .iter()
    .any(cp => {
      let c = t.bidi.get(cp)
      c == BIDI_R || c == BIDI_AL || c == BIDI_AN
    })
  }
  let is_bidi_domain = check_bidi && unicode_labels.iter().any(has_rtl)
  for label in unicode_labels {
    if label.length() > 0 &&
      (is_bidi_domain || has_rtl(label)) &&
      !t.bidi_rule(label[:]) {
      return None
    }
  }
  Some(out.join("."))
}

// ---------------------------------------------------------------------------
// RFC 3492 Punycode.

///|
let punycode_base : Int64 = 36L

///|
let punycode_tmin : Int64 = 1L

///|
let punycode_tmax : Int64 = 26L

///|
let punycode_skew : Int64 = 38L

///|
let punycode_damp : Int64 = 700L

///|
/// RFC 3492 maxint: every intermediate value must fit in 31 bits.
let punycode_maxint : Int64 = 0x7FFFFFFFL

///|
/// RFC 3492 section 6.1 bias adaptation.
fn punycode_adapt(delta : Int64, numpoints : Int64, first : Bool) -> Int64 {
  let mut delta = if first { delta / punycode_damp } else { delta / 2L }
  delta = delta + delta / numpoints
  let mut k = 0L
  while delta > (punycode_base - punycode_tmin) * punycode_tmax / 2L {
    delta = delta / (punycode_base - punycode_tmin)
    k = k + punycode_base
  }
  k + (punycode_base - punycode_tmin + 1L) * delta / (delta + punycode_skew)
}

///|
/// Threshold t for digit position k (RFC 3492 section 6.2 / 6.3).
fn punycode_threshold(k : Int64, bias : Int64) -> Int64 {
  if k <= bias {
    punycode_tmin
  } else if k >= bias + punycode_tmax {
    punycode_tmax
  } else {
    k - bias
  }
}

///|
/// Digit value 0..35 as a lower-case basic code point (a-z, 0-9).
fn punycode_digit(d : Int64) -> Char {
  let d = d.to_int()
  if d < 26 {
    (d + 'a'.to_int()).unsafe_to_char()
  } else {
    (d - 26 + '0'.to_int()).unsafe_to_char()
  }
}

///|
/// Value of a basic code point used as a digit (case-insensitive).
fn punycode_digit_value(c : Char) -> Int64? {
  if c >= 'a' && c <= 'z' {
    Some((c.to_int() - 'a'.to_int()).to_int64())
  } else if c >= 'A' && c <= 'Z' {
    Some((c.to_int() - 'A'.to_int()).to_int64())
  } else if c >= '0' && c <= '9' {
    Some((c.to_int() - '0'.to_int() + 26).to_int64())
  } else {
    None
  }
}

///|
/// Encode a string with RFC 3492 Punycode (no "xn--" prefix): the basic
/// (ASCII) code points are copied in order (case preserved), followed by "-"
/// when there are any, then the deltas for the other code points as lower-case
/// base-36 digits. For example "bücher" encodes to "bcher-kva" and
/// "3年B組金八先生" to "3B-ww4c5e180e575a65lsy2b". None when the input is too
/// long for 31-bit arithmetic (RFC 3492 overflow).
pub fn punycode_encode(input : String) -> String? {
  let cps : Array[Int64] = []
  for c in input {
    cps.push(c.to_int().to_int64())
  }
  let out = StringBuilder()
  let mut b = 0L
  for cp in cps {
    if cp < 0x80L {
      out.write_char(cp.to_int().unsafe_to_char())
      b = b + 1L
    }
  }
  let total = cps.length().to_int64()
  let mut h = b
  if b > 0L {
    out.write_char('-')
  }
  let mut n = 0x80L
  let mut delta = 0L
  let mut bias = 72L
  while h < total {
    let mut m = punycode_maxint
    for cp in cps {
      if cp >= n && cp < m {
        m = cp
      }
    }
    if m - n > (punycode_maxint - delta) / (h + 1L) {
      return None
    }
    delta = delta + (m - n) * (h + 1L)
    n = m
    for cp in cps {
      if cp < n {
        delta = delta + 1L
        if delta > punycode_maxint {
          return None
        }
      }
      if cp == n {
        let mut q = delta
        let mut k = punycode_base
        while true {
          let t = punycode_threshold(k, bias)
          if q < t {
            break
          }
          out.write_char(punycode_digit(t + (q - t) % (punycode_base - t)))
          q = (q - t) / (punycode_base - t)
          k = k + punycode_base
        }
        out.write_char(punycode_digit(q))
        bias = punycode_adapt(delta, h + 1L, h == b)
        delta = 0L
        h = h + 1L
      }
    }
    delta = delta + 1L
    n = n + 1L
  }
  Some(out.to_string())
}

///|
/// Decode an RFC 3492 Punycode string (no "xn--" prefix): the code points
/// before the last "-" are copied (they must be ASCII), the rest are
/// case-insensitive base-36 digits. For example "bcher-kva" decodes to
/// "bücher". None when the input is malformed: a non-ASCII basic code point,
/// an invalid or truncated digit sequence, 31-bit overflow, or a decoded value
/// that is a surrogate or above U+10FFFF.
pub fn punycode_decode(input : String) -> String? {
  let chars = input.to_array()
  let mut basic = 0
  for i = chars.length() - 1; i >= 0; i = i - 1 {
    if chars[i] == '-' {
      basic = i
      break
    }
  }
  let output : Array[Char] = []
  for j = 0; j < basic; j = j + 1 {
    if chars[j].to_int() >= 0x80 {
      return None
    }
    output.push(chars[j])
  }
  let mut n = 0x80L
  let mut i = 0L
  let mut bias = 72L
  let mut pos = if basic > 0 { basic + 1 } else { 0 }
  while pos < chars.length() {
    let oldi = i
    let mut w = 1L
    let mut k = punycode_base
    while true {
      if pos >= chars.length() {
        return None
      }
      guard punycode_digit_value(chars[pos]) is Some(digit) else { return None }
      pos = pos + 1
      if digit > (punycode_maxint - i) / w {
        return None
      }
      i = i + digit * w
      let t = punycode_threshold(k, bias)
      if digit < t {
        break
      }
      if w > punycode_maxint / (punycode_base - t) {
        return None
      }
      w = w * (punycode_base - t)
      k = k + punycode_base
    }
    let len = output.length().to_int64() + 1L
    bias = punycode_adapt(i - oldi, len, oldi == 0L)
    if i / len > punycode_maxint - n {
      return None
    }
    n = n + i / len
    i = i % len
    if n > 0x10FFFFL || (n >= 0xD800L && n <= 0xDFFFL) {
      return None
    }
    output.insert(i.to_int(), n.to_int().unsafe_to_char())
    i = i + 1L
  }
  Some(String::from_array(output[:]))
}
