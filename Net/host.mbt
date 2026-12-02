/// - **Overlay**: builder-values — Pure-MoonBit tri-target DomainName (RFC 1123 + RFC 3492 Punycode), Host, HostPort, and hosts file parser.

// =============================================================================
// Internal RFC 3492 Punycode & RFC 1123 domain validation
// =============================================================================

///|
fn is_ascii_letter(cp : Int32) -> Bool {
  (cp >= 65 && cp <= 90) || (cp >= 97 && cp <= 122)
}

///|
fn is_ascii_digit(cp : Int32) -> Bool {
  cp >= 48 && cp <= 57
}

///|
fn to_ascii_lower_cp(cp : Int32) -> Int32 {
  if cp >= 65 && cp <= 90 {
    cp + 32
  } else {
    cp
  }
}

///|
fn is_valid_ascii_label_char(cp : Int32) -> Bool {
  is_ascii_letter(cp) || is_ascii_digit(cp) || cp == 45 || cp == 95
}

///|
fn punycode_digit(d : Int32) -> Char {
  if d < 26 {
    (97 + d).unsafe_to_char()
  } else {
    (48 + (d - 26)).unsafe_to_char()
  }
}

///|
fn punycode_adapt(
  delta : Int32,
  num_points : Int32,
  first_time : Bool,
) -> Int32 {
  let mut d = if first_time { delta / 700 } else { delta / 2 }
  d = d + d / num_points
  let mut k = 0
  while d > 455 {
    d = d / 35
    k = k + 36
  }
  k + 36 * d / (d + 38)
}

///|
fn is_idna_disallowed_cp(cp : Int32) -> Bool {
  if cp < 0x20 || (cp >= 0x7F && cp <= 0x9F) || cp > 0x10FFFF {
    return true
  }
  if cp >= 0xD800 && cp <= 0xDFFF {
    return true
  }
  // Whitespace, invisible format controls, and non-characters
  if cp == 0x00A0 ||
    cp == 0x1680 ||
    (cp >= 0x2000 && cp <= 0x200B) ||
    cp == 0x2028 ||
    cp == 0x2029 ||
    cp == 0x202F ||
    cp == 0x205F ||
    cp == 0x3000 ||
    cp == 0xFEFF ||
    (cp >= 0xFDD0 && cp <= 0xFDEF) ||
    (cp & 0xFFFF) == 0xFFFE ||
    (cp & 0xFFFF) == 0xFFFF {
    return true
  }
  false
}

///|
/// Unicode case-folding for IDNA/UTS #46 non-transitional mapping across Latin,
/// Greek, Cyrillic, Armenian, and fullwidth ASCII ranges.
fn idna_fold_codepoint(cp : Int32, out : Array[Int32]) -> Bool {
  if is_idna_disallowed_cp(cp) {
    return false
  }
  if cp < 128 {
    let low = to_ascii_lower_cp(cp)
    if !is_valid_ascii_label_char(low) {
      return false
    }
    out.push(low)
    return true
  }
  // Fullwidth ASCII letters, digits, hyphen, underscore
  if cp >= 0xFF21 && cp <= 0xFF3A {
    out.push(cp - 0xFF21 + 97)
    return true
  }
  if cp >= 0xFF41 && cp <= 0xFF5A {
    out.push(cp - 0xFF41 + 97)
    return true
  }
  if cp >= 0xFF10 && cp <= 0xFF19 {
    out.push(cp - 0xFF10 + 48)
    return true
  }
  if cp == 0xFF0D {
    out.push(45)
    return true
  }
  if cp == 0xFF3F {
    out.push(95)
    return true
  }
  // Latin-1 Supplement uppercase À..Þ (excluding × U+00D7)
  if cp >= 0x00C0 && cp <= 0x00DE && cp != 0x00D7 {
    out.push(cp + 32)
    return true
  }
  // Latin Extended-A
  if cp == 0x0130 {
    // Turkish dotted capital I -> i + combining dot above (UTS #46)
    out.push(0x0069)
    out.push(0x0307)
    return true
  }
  if cp == 0x0178 {
    out.push(0x00FF)
    return true
  }
  if (cp >= 0x0100 && cp <= 0x012E && cp % 2 == 0) ||
    (cp >= 0x0132 && cp <= 0x0136 && cp % 2 == 0) ||
    (cp >= 0x0139 && cp <= 0x0147 && cp % 2 == 1) ||
    (cp >= 0x014A && cp <= 0x0176 && cp % 2 == 0) ||
    (cp >= 0x0179 && cp <= 0x017D && cp % 2 == 1) {
    out.push(cp + 1)
    return true
  }
  // Latin Extended-B common pairs
  if (cp >= 0x01CD && cp <= 0x01DB && cp % 2 == 1) ||
    (cp >= 0x01DE && cp <= 0x01EE && cp % 2 == 0) ||
    (cp >= 0x01F8 && cp <= 0x021E && cp % 2 == 0) ||
    (cp >= 0x0222 && cp <= 0x0232 && cp % 2 == 0) {
    out.push(cp + 1)
    return true
  }
  // Greek & Coptic
  if cp == 0x0386 {
    out.push(0x03AC)
    return true
  }
  if cp >= 0x0388 && cp <= 0x038A {
    out.push(cp + 37)
    return true
  }
  if cp == 0x038C {
    out.push(0x03CC)
    return true
  }
  if cp >= 0x038E && cp <= 0x038F {
    out.push(cp + 63)
    return true
  }
  if (cp >= 0x0391 && cp <= 0x03A1) || (cp >= 0x03A3 && cp <= 0x03AB) {
    out.push(cp + 32)
    return true
  }
  // Cyrillic
  if cp >= 0x0400 && cp <= 0x040F {
    out.push(cp + 80)
    return true
  }
  if cp >= 0x0410 && cp <= 0x042F {
    out.push(cp + 32)
    return true
  }
  if (cp >= 0x0460 && cp <= 0x0480 && cp % 2 == 0) ||
    (cp >= 0x048A && cp <= 0x04BE && cp % 2 == 0) ||
    (cp >= 0x04C1 && cp <= 0x04CD && cp % 2 == 1) ||
    (cp >= 0x04D0 && cp <= 0x052E && cp % 2 == 0) {
    out.push(cp + 1)
    return true
  }
  // Armenian
  if cp >= 0x0531 && cp <= 0x0556 {
    out.push(cp + 48)
    return true
  }
  // Latin Extended Additional (including capital sharp S ẞ -> ß)
  if cp == 0x1E9E {
    out.push(0x00DF)
    return true
  }
  if (cp >= 0x1E00 && cp <= 0x1E94 && cp % 2 == 0) ||
    (cp >= 0x1EA0 && cp <= 0x1EFE && cp % 2 == 0) {
    out.push(cp + 1)
    return true
  }
  // Greek Extended uppercase precomposed ranges
  if (cp >= 0x1F08 && cp <= 0x1F0F) ||
    (cp >= 0x1F18 && cp <= 0x1F1D) ||
    (cp >= 0x1F28 && cp <= 0x1F2F) ||
    (cp >= 0x1F38 && cp <= 0x1F3F) ||
    (cp >= 0x1F48 && cp <= 0x1F4D) ||
    (cp >= 0x1F68 && cp <= 0x1F6F) {
    out.push(cp - 8)
    return true
  }
  out.push(cp)
  true
}

///|
fn punycode_decode_digit(cp : Int32) -> Int32 {
  if cp >= 97 && cp <= 122 {
    cp - 97
  } else if cp >= 65 && cp <= 90 {
    cp - 65
  } else if cp >= 48 && cp <= 57 {
    cp - 48 + 26
  } else {
    -1
  }
}

///|
/// Pure-MoonBit RFC 3492 Punycode encoder for a single folded Unicode codepoint array.
fn punycode_encode_cps(cps : Array[Int32]) -> String? {
  let out = StringBuilder()
  out.write_string("xn--")
  let mut basic_count = 0
  for cp in cps {
    if cp < 128 {
      if !is_valid_ascii_label_char(cp) {
        return None
      }
      out.write_char(cp.unsafe_to_char())
      basic_count = basic_count + 1
    }
  }
  if basic_count == cps.length() {
    return None
  }
  if basic_count > 0 {
    out.write_char('-')
  }
  let total = cps.length()
  let mut handled = basic_count
  let mut n = 128
  let mut delta = 0
  let mut bias = 72
  while handled < total {
    let mut m = 0x110000
    for cp in cps {
      if cp >= n && cp < m {
        m = cp
      }
    }
    if m == 0x110000 {
      return None
    }
    let step = (m - n).to_int64() * (handled + 1).to_int64()
    if step > 0x7fffffffL {
      return None
    }
    delta = delta + step.to_int()
    n = m
    for cp in cps {
      if cp < n {
        delta = delta + 1
        if delta < 0 {
          return None
        }
      } else if cp == n {
        let mut q = delta
        let mut k = 36
        while true {
          let t = if k <= bias {
            1
          } else if k >= bias + 26 {
            26
          } else {
            k - bias
          }
          if q < t {
            break
          }
          let rem = q - t
          let base_minus_t = 36 - t
          out.write_char(punycode_digit(t + rem % base_minus_t))
          q = rem / base_minus_t
          k = k + 36
        }
        out.write_char(punycode_digit(q))
        bias = punycode_adapt(delta, handled + 1, handled == basic_count)
        delta = 0
        handled = handled + 1
      }
    }
    delta = delta + 1
    n = n + 1
  }
  Some(out.to_string())
}

///|
/// Pure-MoonBit RFC 3492 Punycode encoder for a single non-ASCII Unicode label.
fn punycode_encode_label(label : StringView) -> String? {
  // Every folded code point yields at least one output character, so a label of
  // more than 63 characters can never fit; reject it before the quadratic encoder.
  let mut raw_len = 0
  for _ in label {
    raw_len = raw_len + 1
    if raw_len > 63 {
      return None
    }
  }
  let cps : Array[Int32] = []
  for ch in label {
    if !idna_fold_codepoint(ch.to_int(), cps) {
      return None
    }
  }
  if cps.is_empty() {
    return None
  }
  if cps[0] == 45 || cps[cps.length() - 1] == 45 {
    return None
  }
  let mut has_non_ascii = false
  for cp in cps {
    if cp >= 128 {
      has_non_ascii = true
      break
    }
  }
  if !has_non_ascii {
    // Fullwidth forms fold to plain ASCII; an `xn--` result must still be a valid
    // A-label, exactly as if it had been written in ASCII.
    let sb = StringBuilder()
    for cp in cps {
      sb.write_char(cp.unsafe_to_char())
    }
    let ascii = sb.to_string()
    if ascii.has_prefix("xn--") && !validate_punycode_alabel(ascii) {
      return None
    }
    return Some(ascii)
  }
  if cps.length() >= 4 && cps[2] == 45 && cps[3] == 45 {
    return None
  }
  punycode_encode_cps(cps)
}

///|
/// Pure-MoonBit RFC 3492 Punycode decoder & IDNA A-label validator for a lowercase `xn--` label.
fn validate_punycode_alabel(alabel : String) -> Bool {
  if !alabel.has_prefix("xn--") || alabel.length() <= 4 {
    return false
  }
  let payload = alabel[4:]
  let plen = payload.length()
  let mut last_dash = -1
  for i = 0; i < plen; i = i + 1 {
    if payload.code_unit_at(i) == 45 {
      last_dash = i
    }
  }
  let output : Array[Int32] = []
  let mut idx = 0
  if last_dash >= 0 {
    // There must be at least one extended character after the delimiter.
    if last_dash == plen - 1 {
      return false
    }
    for j = 0; j < last_dash; j = j + 1 {
      let c = payload.code_unit_at(j).to_int()
      if c >= 128 || !is_valid_ascii_label_char(c) {
        return false
      }
      output.push(c)
    }
    idx = last_dash + 1
  }
  let mut n = 128
  let mut i = 0
  let mut bias = 72
  let mut decoded_non_ascii = false
  while idx < plen {
    let oldi = i
    let mut w = 1L
    let mut k = 36
    let mut finished = false
    while idx < plen {
      let digit = punycode_decode_digit(payload.code_unit_at(idx).to_int())
      idx = idx + 1
      if digit < 0 {
        return false
      }
      let next_i = i.to_int64() + digit.to_int64() * w
      if next_i > 0x7fffffffL {
        return false
      }
      i = next_i.to_int()
      let t = if k <= bias { 1 } else if k >= bias + 26 { 26 } else { k - bias }
      if digit < t {
        finished = true
        break
      }
      let next_w = w * (36 - t).to_int64()
      if next_w > 0x7fffffffL {
        return false
      }
      w = next_w
      k = k + 36
    }
    if !finished {
      return false
    }
    let out_len = output.length() + 1
    bias = punycode_adapt(i - oldi, out_len, oldi == 0)
    let next_n = n.to_int64() + (i / out_len).to_int64()
    if next_n > 0x10FFFFL {
      return false
    }
    n = next_n.to_int()
    if is_idna_disallowed_cp(n) {
      return false
    }
    i = i % out_len
    output.insert(i, n)
    decoded_non_ascii = true
    i = i + 1
  }
  if !decoded_non_ascii || output.is_empty() {
    return false
  }
  if output[0] == 45 || output[output.length() - 1] == 45 {
    return false
  }
  if output.length() >= 4 && output[2] == 45 && output[3] == 45 {
    return false
  }
  // Verify canonical case-folded round-trip: re-folding & re-encoding must equal alabel.
  let folded : Array[Int32] = []
  for cp in output {
    if !idna_fold_codepoint(cp, folded) {
      return false
    }
  }
  match punycode_encode_cps(folded) {
    Some(reencoded) => reencoded == alabel
    None => false
  }
}

///|
fn is_numeric_or_hex_label(label : String) -> Bool {
  let len = label.length()
  if len == 0 {
    return false
  }
  let mut all_digits = true
  for i = 0; i < len; i = i + 1 {
    let c = label.code_unit_at(i)
    if c < 48 || c > 57 {
      all_digits = false
      break
    }
  }
  if all_digits {
    return true
  }
  if len >= 2 && label.code_unit_at(0) == 48 && label.code_unit_at(1) == 120 {
    for i = 2; i < len; i = i + 1 {
      if hex_digit_value(label.code_unit_at(i)) < 0 {
        return false
      }
    }
    return true
  }
  false
}

///|
fn is_domain_dot_char(ch : Char) -> Bool {
  let cp = ch.to_int()
  cp == 46 || cp == 0x3002 || cp == 0xFF0E || cp == 0xFF61
}

///|
fn normalize_domain_name(input : StringView) -> String raise NetAddressError {
  if input == "." {
    return "."
  }
  // Normalize Unicode IDNA label separators (。, ．, ｡) to ASCII '.'
  let sep_sb = StringBuilder()
  let mut has_idna_sep = false
  for ch in input {
    if is_domain_dot_char(ch) {
      if ch != '.' {
        has_idna_sep = true
      }
      sep_sb.write_char('.')
    } else {
      sep_sb.write_char(ch)
    }
  }
  let normalized_dots : StringView = if has_idna_sep {
    sep_sb.to_string()[:]
  } else {
    input
  }
  if normalized_dots == "." {
    return "."
  }
  let has_trailing_dot = normalized_dots.length() > 0 &&
    normalized_dots.code_unit_at(normalized_dots.length() - 1) == 46
  let rel = if has_trailing_dot {
    normalized_dots[0:normalized_dots.length() - 1]
  } else {
    normalized_dots
  }
  if rel.length() == 0 {
    raise net_err(input.to_owned(), "domain name must not be empty")
  }
  let labels : Array[String] = []
  let len = rel.length()
  let mut start = 0
  for i = 0; i <= len; i = i + 1 {
    if i == len || rel.code_unit_at(i) == 46 {
      let raw_label = rel[start:i]
      if raw_label.length() == 0 {
        raise net_err(input.to_owned(), "domain name labels must not be empty")
      }
      let mut has_non_ascii = false
      for ch in raw_label {
        if ch.to_int() >= 128 {
          has_non_ascii = true
          break
        }
      }
      let norm_label = if has_non_ascii {
        match punycode_encode_label(raw_label) {
          Some(encoded) => encoded
          None =>
            raise net_err(
              input.to_owned(),
              "invalid internationalized domain name label",
            )
        }
      } else {
        let sb = StringBuilder()
        for ch in raw_label {
          let low = to_ascii_lower_cp(ch.to_int())
          if !is_valid_ascii_label_char(low) {
            raise net_err(
              input.to_owned(),
              "domain name labels must contain only letters, digits, hyphens, or underscores",
            )
          }
          sb.write_char(low.unsafe_to_char())
        }
        let ascii = sb.to_string()
        if ascii.has_prefix("xn--") && !validate_punycode_alabel(ascii) {
          raise net_err(
            input.to_owned(),
            "invalid pre-encoded Punycode (xn--) domain label",
          )
        }
        ascii
      }
      if norm_label.length() > 63 {
        raise net_err(
          input.to_owned(),
          "domain name labels must be at most 63 characters",
        )
      }
      if norm_label.code_unit_at(0) == 45 ||
        norm_label.code_unit_at(norm_label.length() - 1) == 45 {
        raise net_err(
          input.to_owned(),
          "domain name labels must not start or end with a hyphen",
        )
      }
      labels.push(norm_label)
      start = i + 1
    }
  }
  if is_numeric_or_hex_label(labels[labels.length() - 1]) {
    raise net_err(
      input.to_owned(),
      "the last domain name label must not be numeric",
    )
  }
  let joined = StringBuilder()
  for i = 0; i < labels.length(); i = i + 1 {
    if i > 0 {
      joined.write_char('.')
    }
    joined.write_string(labels[i])
  }
  let rel_str = joined.to_string()
  if rel_str.length() > 253 {
    raise net_err(
      input.to_owned(),
      "domain name must be at most 253 characters",
    )
  }
  if has_trailing_dot {
    "\{rel_str}."
  } else {
    rel_str
  }
}

// =============================================================================
// DomainName
// =============================================================================

///|
/// Syntactically valid DNS domain name normalized to lowercase ASCII (IDNA Punycode for Unicode labels).
#derive(Eq, Compare, Hash, @debug.Debug)
pub struct DomainName {
  priv name : String
}

///|
/// Parse and normalize a DNS domain name (RFC 1123 + underscore service labels + Punycode).
pub fn DomainName::from_string(
  input : StringView,
) -> DomainName raise NetAddressError {
  { name: normalize_domain_name(input), }
}

///|
/// Return the normalized domain name string.
pub fn DomainName::as_string(self : DomainName) -> String {
  self.name
}

///|
/// Format as the normalized domain name string.
pub fn DomainName::to_string(self : DomainName) -> String {
  self.name
}

///|
pub impl Show for DomainName with fn output(self, logger) {
  logger.write_string(self.name)
}

///|
/// Return the individual dot-separated labels of this domain name (empty for root `"."`).
pub fn DomainName::labels(self : DomainName) -> Array[String] {
  if self.name == "." {
    return []
  }
  let rel = self.to_relative().name
  let out : Array[String] = []
  let mut start = 0
  let len = rel.length()
  for i = 0; i <= len; i = i + 1 {
    if i == len || rel.code_unit_at(i) == 46 {
      out.push(rel[start:i].to_owned())
      start = i + 1
    }
  }
  out
}

///|
/// True when the domain name ends with a trailing dot (`"."`).
pub fn DomainName::is_fully_qualified(self : DomainName) -> Bool {
  self.name.has_suffix(".")
}

///|
/// Append a trailing dot unless this domain name is already fully qualified.
pub fn DomainName::to_fully_qualified(self : DomainName) -> DomainName {
  if self.is_fully_qualified() {
    self
  } else {
    { name: "\{self.name}.", }
  }
}

///|
/// Strip the trailing dot from a fully qualified domain name (preserving root `"."`).
pub fn DomainName::to_relative(self : DomainName) -> DomainName {
  if self.name.length() > 1 && self.is_fully_qualified() {
    { name: self.name[0:self.name.length() - 1].to_owned(), }
  } else {
    self
  }
}

// =============================================================================
// Host
// =============================================================================

///|
/// A host: either a numeric IP address (including scoped IPv6) or a DNS DomainName.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum Host {
  /// Numeric IPv4 or IPv6 (optionally scoped) address.
  Ip(IpAddress)
  /// Normalized DNS domain name.
  Domain(DomainName)
}

///|
/// Parse a host as a numeric IP address (or scoped IPv6 literal) or a DNS domain name.
pub fn Host::from_string(input : StringView) -> Host raise NetAddressError {
  if index_of_char(input, 37, 0) >= 0 {
    return Ip(V6(scoped_ipv6_literal_from_string(input)))
  }
  if index_of_char(input, 58, 0) >= 0 {
    return Ip(V6(Ipv6Address::parse(input)))
  }
  let mut digits_and_dots = input.length() > 0
  for i = 0; i < input.length(); i = i + 1 {
    let ch = input.code_unit_at(i)
    if !((ch >= 48 && ch <= 57) || ch == 46) {
      digits_and_dots = false
      break
    }
  }
  if digits_and_dots {
    let parsed : Ipv4Address? = try Some(Ipv4Address::parse(input)) catch {
      _ => None
    } noraise {
      v => v
    }
    if parsed is Some(v4) {
      return Ip(V4(v4))
    }
  }
  Domain(DomainName::from_string(input))
}

///|
/// True when this Host is a numeric IP address.
pub fn Host::is_ip(self : Host) -> Bool {
  self is Ip(_)
}

///|
/// True when this Host is a DNS domain name.
pub fn Host::is_domain(self : Host) -> Bool {
  self is Domain(_)
}

///|
/// Format this Host without brackets.
pub fn Host::format(self : Host) -> String {
  match self {
    Ip(ip) => ip.to_string()
    Domain(d) => d.to_string()
  }
}

///|
/// Format this Host without brackets.
pub fn Host::to_string(self : Host) -> String {
  self.format()
}

///|
pub impl Show for Host with fn output(self, logger) {
  logger.write_string(self.to_string())
}

// =============================================================================
// HostPort
// =============================================================================

///|
/// An unresolved host and TCP/UDP port endpoint (`0..=65535`).
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) struct HostPort {
  host : Host
  port : Int32
}

///|
/// Construct a checked HostPort endpoint.
pub fn HostPort::make(
  host : Host,
  port : Int32,
) -> HostPort raise NetAddressError {
  if port < 0 || port > 65535 {
    raise net_err(
      "\{host}:\{port}",
      "port must be an integer from 0 through 65535",
    )
  }
  { host, port, }
}

///|
/// Parse `host:port`, `[IPv6]:port`, or `[IPv6%zone]:port`.
pub fn HostPort::from_string(
  input : StringView,
) -> HostPort raise NetAddressError {
  let len = input.length()
  if len == 0 {
    raise net_err(input.to_owned(), "expected host:port")
  }
  let (host_text, port_text) = if input.code_unit_at(0) == 91 {
    let close = index_of_char(input, 93, 1)
    if close < 0 || close + 1 >= len || input.code_unit_at(close + 1) != 58 {
      raise net_err(input.to_owned(), "expected [IPv6]:port")
    }
    let h = input[1:close]
    if index_of_char(h, 58, 0) < 0 {
      raise net_err(input.to_owned(), "only IPv6 addresses use brackets")
    }
    (h, input[close + 2:])
  } else {
    let sep = last_index_of_char(input, 58)
    if sep < 0 {
      raise net_err(input.to_owned(), "expected host:port")
    }
    if index_of_char(input, 58, 0) != sep {
      raise net_err(input.to_owned(), "IPv6 addresses must be bracketed")
    }
    (input[0:sep], input[sep + 1:])
  }
  guard parse_unpadded_decimal(port_text, 65535) is Some(port) else {
    raise net_err(
      input.to_owned(),
      "port must be an unpadded integer from 0 through 65535",
    )
  }
  { host: Host::from_string(host_text), port, }
}

///|
/// Format as `host:port`, bracketing IPv6 hosts (`[::1]:8080`).
pub fn HostPort::format(self : HostPort) -> String {
  let h = self.host.format()
  if h.contains(":") {
    "[\{h}]:\{self.port}"
  } else {
    "\{h}:\{self.port}"
  }
}

///|
/// Format as `host:port`, bracketing IPv6 hosts.
pub fn HostPort::to_string(self : HostPort) -> String {
  self.format()
}

///|
pub impl Show for HostPort with fn output(self, logger) {
  logger.write_string(self.to_string())
}

// =============================================================================
// Effect Host-compatible top-level helpers & hosts file parser
// =============================================================================

///|
/// Parse and normalize a DNS domain name string.
pub fn domain_name_from_string(
  input : StringView,
) -> DomainName raise NetAddressError {
  DomainName::from_string(input)
}

///|
/// Parse a host string as a numeric IP, scoped IPv6 literal, or DNS domain name.
pub fn host_from_string(input : StringView) -> Host raise NetAddressError {
  Host::from_string(input)
}

///|
/// Construct a checked HostPort from a Host and port.
pub fn host_port(host : Host, port : Int32) -> HostPort raise NetAddressError {
  HostPort::make(host, port)
}

///|
/// Parse a `host:port` or `[IPv6]:port` string into a HostPort.
pub fn host_port_from_string(
  input : StringView,
) -> HostPort raise NetAddressError {
  HostPort::from_string(input)
}

///|
/// Format a Host without brackets.
pub fn format_host(host : Host) -> String {
  host.format()
}

///|
/// Flexible input accepted by `domain_name_from_input` (Effect `Host.DomainNameInput`).
#derive(Eq, @debug.Debug)
pub(all) enum DomainNameInput {
  Domain(DomainName)
  Text(String)
}

///|
/// Flexible input accepted by `host_from_input` (Effect `Host.HostInput`).
#derive(Eq, @debug.Debug)
pub(all) enum HostInput {
  Host(Host)
  Ip(IpAddressInput)
  Text(String)
}

///|
/// Flexible input accepted by `host_port_from_input` (Effect `Host.HostPortInput`).
#derive(Eq, @debug.Debug)
pub(all) enum HostPortInput {
  Endpoint(HostPort)
  Text(String)
  Parts(host~ : HostInput, port~ : Int32)
}

///|
/// Convert a `DomainNameInput` into a normalized `DomainName`
/// (Effect `Host.domainNameFromInput`).
pub fn domain_name_from_input(
  input : DomainNameInput,
) -> DomainName raise NetAddressError {
  match input {
    Domain(d) => d
    Text(s) => DomainName::from_string(s[:])
  }
}

///|
/// Convert a trusted `DomainNameInput` into a `DomainName`, aborting on invalid input
/// (Effect `Host.domainNameFromInputUnsafe`).
pub fn domain_name_from_input_unsafe(input : DomainNameInput) -> DomainName {
  domain_name_from_input(input) catch {
    err => abort(err.message())
  }
}

///|
/// Convert a `HostInput` into a `Host` (Effect `Host.hostFromInput`).
pub fn host_from_input(input : HostInput) -> Host raise NetAddressError {
  match input {
    Host(h) => h
    Ip(ip_in) => Ip(ip_from_input(ip_in))
    Text(s) => Host::from_string(s[:])
  }
}

///|
/// Convert a trusted `HostInput` into a `Host`, aborting on invalid input
/// (Effect `Host.hostFromInputUnsafe`).
pub fn host_from_input_unsafe(input : HostInput) -> Host {
  host_from_input(input) catch {
    err => abort(err.message())
  }
}

///|
/// Convert a `HostPortInput` into a checked `HostPort` (Effect `Host.hostPortFromInput`).
pub fn host_port_from_input(
  input : HostPortInput,
) -> HostPort raise NetAddressError {
  match input {
    Endpoint(hp) => hp
    Text(s) => HostPort::from_string(s[:])
    Parts(host~, port~) => HostPort::make(host_from_input(host), port)
  }
}

///|
/// Convert a trusted `HostPortInput` into a `HostPort`, aborting on invalid input
/// (Effect `Host.hostPortFromInputUnsafe`).
pub fn host_port_from_input_unsafe(input : HostPortInput) -> HostPort {
  host_port_from_input(input) catch {
    err => abort(err.message())
  }
}

///|
/// Format a HostPort, bracketing IPv6 hosts.
pub fn format_host_port(hp : HostPort) -> String {
  hp.format()
}

///|
fn split_ascii_whitespace(s : StringView) -> Array[StringView] {
  let out : Array[StringView] = []
  let len = s.length()
  let mut i = 0
  while i < len {
    while i < len {
      let c = s.code_unit_at(i)
      if c == 32 || c == 9 || c == 13 || c == 10 {
        i = i + 1
      } else {
        break
      }
    }
    let start = i
    while i < len {
      let c = s.code_unit_at(i)
      if c == 32 || c == 9 || c == 13 || c == 10 {
        break
      }
      i = i + 1
    }
    if i > start {
      out.push(s[start:i])
    }
  }
  out
}

///|
/// Parse an `/etc/hosts`-style text table into a map from relative DomainNames to unique IpAddresses.
/// Invalid lines and comments starting with `#` are skipped.
pub fn parse_hosts_file(text : StringView) -> Map[DomainName, Array[IpAddress]] {
  let table : Map[DomainName, Array[IpAddress]] = Map([])
  let len = text.length()
  let mut start = 0
  for i = 0; i <= len; i = i + 1 {
    if i == len || text.code_unit_at(i) == 10 {
      let mut line = text[start:i]
      if line.length() > 0 && line.code_unit_at(line.length() - 1) == 13 {
        line = line[0:line.length() - 1]
      }
      let hash = index_of_char(line, 35, 0)
      let content = if hash >= 0 { line[0:hash] } else { line }
      let tokens = split_ascii_whitespace(content)
      if tokens.length() >= 2 {
        let parsed_ip : IpAddress? = try
          Some(IpAddress::parse(tokens[0]))
        catch {
          _ => None
        } noraise {
          v => v
        }
        if parsed_ip is Some(ip) {
          for j = 1; j < tokens.length(); j = j + 1 {
            let parsed_dom : DomainName? = try
              Some(DomainName::from_string(tokens[j]))
            catch {
              _ => None
            } noraise {
              v => v
            }
            if parsed_dom is Some(domain) {
              let key = domain.to_relative()
              match table.get(key) {
                Some(list) => if !list.contains(ip) { list.push(ip) }
                None => table[key] = [ip]
              }
            }
          }
        }
      }
      start = i + 1
    }
  }
  table
}
