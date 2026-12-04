/// - **Overlay**: builder-values — Pure-MoonBit tri-target IPv4, IPv6 (RFC 5952 + zone/IPv4-mapped), MAC, InetAddress, UnixPathAddress, and NetSocketAddress value algebra.

///|
/// Failure when parsing or constructing a network address, CIDR prefix, interface, or host.
#derive(Eq, @debug.Debug)
pub(all) suberror NetAddressError {
  /// The supplied input could not be parsed or failed validation.
  InvalidAddress(input~ : String, message~ : String)
}

///|
/// The error message, exactly as Effect's `NetAddressError.message` (the input
/// is not part of it; `Show` prefixes it as `NetAddressError(<input>): `).
pub fn NetAddressError::message(self : NetAddressError) -> String {
  match self {
    InvalidAddress(message~, ..) => message
  }
}

///|
pub impl Show for NetAddressError with fn output(self, logger) {
  match self {
    InvalidAddress(input~, message~) =>
      logger.write_string("NetAddressError(\{input}): \{message}")
  }
}

///|
fn net_err(input : String, message : String) -> NetAddressError {
  InvalidAddress(input~, message~)
}

///|
/// Internet Protocol address family (IPv4 or IPv6).
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum IpFamily {
  /// 32-bit IPv4 family.
  IPv4
  /// 128-bit IPv6 family.
  IPv6
}

///|
/// Format an IpFamily as `"IPv4"` or `"IPv6"`.
pub fn IpFamily::to_string(self : IpFamily) -> String {
  match self {
    IPv4 => "IPv4"
    IPv6 => "IPv6"
  }
}

///|
pub impl Show for IpFamily with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Bit width for an IpFamily (32 for IPv4, 128 for IPv6).
pub fn IpFamily::width(self : IpFamily) -> Int32 {
  match self {
    IPv4 => 32
    IPv6 => 128
  }
}

// =============================================================================
// Internal parsing & hex helpers
// =============================================================================

///|
fn hex_digit_value(ch : UInt16) -> Int32 {
  if ch >= 48 && ch <= 57 {
    ch.to_int() - 48
  } else if ch >= 65 && ch <= 70 {
    ch.to_int() - 55
  } else if ch >= 97 && ch <= 102 {
    ch.to_int() - 87
  } else {
    -1
  }
}

///|
fn hex_char(n : Int32) -> Char {
  if n < 10 {
    (48 + n).unsafe_to_char()
  } else {
    (87 + n).unsafe_to_char()
  }
}

///|
fn format_hex_u16(val : Int32) -> String {
  if val == 0 {
    return "0"
  }
  let buf = StringBuilder()
  let mut started = false
  let mut shift = 12
  while shift >= 0 {
    let nib = (val >> shift) & 0xf
    if nib != 0 || started {
      buf.write_char(hex_char(nib))
      started = true
    }
    shift = shift - 4
  }
  buf.to_string()
}

///|
fn format_hex_byte(b : Byte) -> String {
  let v = b.to_int()
  let buf = StringBuilder()
  buf.write_char(hex_char((v >> 4) & 0xf))
  buf.write_char(hex_char(v & 0xf))
  buf.to_string()
}

///|
fn parse_uint_decimal(s : StringView) -> UInt32? {
  let len = s.length()
  if len == 0 {
    return None
  }
  let mut acc : UInt64 = 0UL
  for i = 0; i < len; i = i + 1 {
    let ch = s.code_unit_at(i)
    if ch < 48 || ch > 57 {
      return None
    }
    acc = acc * 10UL + (ch.to_int() - 48).to_uint64()
    if acc > 0xffffffffUL {
      return None
    }
  }
  Some(acc.to_uint())
}

///|
/// Splits like JavaScript's String.prototype.split with a non-empty separator.
fn net_split(s : StringView, sep : String) -> Array[StringView] {
  let out : Array[StringView] = []
  let len = s.length()
  let slen = sep.length()
  let mut start = 0
  let mut i = 0
  while i + slen <= len {
    let mut hit = true
    for k = 0; k < slen; k = k + 1 {
      if s.code_unit_at(i + k) != sep.code_unit_at(k) {
        hit = false
        break
      }
    }
    if hit {
      out.push(s[start:i])
      i = i + slen
      start = i
    } else {
      i = i + 1
    }
  }
  out.push(s[start:len])
  out
}

///|
fn net_contains_char(s : StringView, code : UInt16) -> Bool {
  for i = 0; i < s.length(); i = i + 1 {
    if s.code_unit_at(i) == code {
      return true
    }
  }
  false
}

///|
/// Parses dotted-decimal IPv4 with Effect's checks and messages, in Effect's order.
fn parse_ipv4_effect(input : StringView) -> UInt32 raise NetAddressError {
  let parts = net_split(input, ".")
  let mut shape_ok = parts.length() == 4
  if shape_ok {
    for part in parts {
      if part.length() < 1 || part.length() > 3 {
        shape_ok = false
        break
      }
      for i = 0; i < part.length(); i = i + 1 {
        let ch = part.code_unit_at(i)
        if ch < 48 || ch > 57 {
          shape_ok = false
          break
        }
      }
    }
  }
  if !shape_ok {
    raise net_err(input.to_owned(), "expected exactly four decimal octets")
  }
  for part in parts {
    if part.length() > 1 && part.code_unit_at(0) == 48 {
      raise net_err(input.to_owned(), "leading zeroes are not allowed")
    }
  }
  let mut value : UInt32 = 0U
  for part in parts {
    let mut n = 0
    for i = 0; i < part.length(); i = i + 1 {
      n = n * 10 + (part.code_unit_at(i).to_int() - 48)
    }
    if n > 255 {
      raise net_err(input.to_owned(), "octets must be at most 255")
    }
    value = (value << 8) | n.reinterpret_as_uint()
  }
  value
}

///|
fn parse_hex_segment(s : StringView) -> Int32? {
  let len = s.length()
  if len == 0 || len > 4 {
    return None
  }
  let mut val = 0
  for i = 0; i < len; i = i + 1 {
    let d = hex_digit_value(s.code_unit_at(i))
    if d < 0 {
      return None
    }
    val = (val << 4) | d
  }
  Some(val)
}

///|
/// Parses a bare IPv6 address into eight segments with Effect's checks and
/// messages, in Effect's order (`parseIpv6Segments`).
fn parse_ipv6_segments_effect(
  input : StringView,
) -> Array[Int32] raise NetAddressError {
  if net_contains_char(input, 91) ||
    net_contains_char(input, 93) ||
    net_contains_char(input, 37) {
    raise net_err(
      input.to_owned(),
      "brackets and zone identifiers are not valid in a bare IPv6 address",
    )
  }
  let halves = net_split(input, "::")
  if halves.length() > 2 {
    raise net_err(input.to_owned(), "only one compression marker is allowed")
  }
  let compressed = halves.length() == 2
  let head : Array[StringView] = if halves[0].length() == 0 {
    []
  } else {
    net_split(halves[0], ":")
  }
  let tail : Array[StringView] = if compressed && halves[1].length() > 0 {
    net_split(halves[1], ":")
  } else {
    []
  }
  if head.iter().any(p => p.length() == 0) ||
    tail.iter().any(p => p.length() == 0) {
    raise net_err(
      input.to_owned(),
      "empty segments are only valid in the compression marker",
    )
  }
  let trailing : StringView = if tail.length() > 0 {
    tail[tail.length() - 1]
  } else if head.length() > 0 {
    head[head.length() - 1]
  } else {
    ""
  }
  let embedded : Array[Int32] = []
  if net_contains_char(trailing, 46) {
    if compressed && tail.length() == 0 {
      raise net_err(input.to_owned(), "embedded IPv4 syntax must be trailing")
    }
    let v4 = parse_ipv4_effect(trailing)
    embedded.push(((v4 >> 16) & 0xffffU).reinterpret_as_int())
    embedded.push((v4 & 0xffffU).reinterpret_as_int())
    if tail.length() > 0 {
      tail.pop() |> ignore
    } else {
      head.pop() |> ignore
    }
  }
  let explicit = head.length() + tail.length() + embedded.length()
  if compressed {
    if explicit >= 8 {
      raise net_err(
        input.to_owned(),
        "compression must replace at least one segment",
      )
    }
  } else if explicit != 8 {
    raise net_err(input.to_owned(), "expected eight segments")
  }
  let out : Array[Int32] = Array(capacity=8)
  let tail_values : Array[Int32] = []
  for part in head {
    guard parse_hex_segment(part) is Some(v) else {
      raise net_err(
        input.to_owned(),
        "segments must contain one through four hexadecimal digits",
      )
    }
    out.push(v)
  }
  for part in tail {
    guard parse_hex_segment(part) is Some(v) else {
      raise net_err(
        input.to_owned(),
        "segments must contain one through four hexadecimal digits",
      )
    }
    tail_values.push(v)
  }
  for _i = 0; _i < 8 - explicit; _i = _i + 1 {
    out.push(0)
  }
  out.append(tail_values)
  out.append(embedded)
  out
}

///|
/// True for a code unit Effect's scope check rejects (`[%[\\]/\\s\\p{Cc}]`).
fn invalid_zone_char(ch : UInt16) -> Bool {
  let c = ch.to_int()
  c == 37 ||
  c == 91 ||
  c == 93 ||
  c == 47 ||
  c <= 32 ||
  (c >= 127 && c <= 159) ||
  c == 0xa0 ||
  c == 0x1680 ||
  (c >= 0x2000 && c <= 0x200a) ||
  c == 0x2028 ||
  c == 0x2029 ||
  c == 0x202f ||
  c == 0x205f ||
  c == 0x3000 ||
  c == 0xfeff
}

///|
fn index_of_char(s : StringView, code : UInt16, from : Int32) -> Int32 {
  let len = s.length()
  for i = from; i < len; i = i + 1 {
    if s.code_unit_at(i) == code {
      return i
    }
  }
  -1
}

///|
fn last_index_of_char(s : StringView, code : UInt16) -> Int32 {
  let mut i = s.length() - 1
  while i >= 0 {
    if s.code_unit_at(i) == code {
      return i
    }
    i = i - 1
  }
  -1
}

// =============================================================================
// Ipv4Address
// =============================================================================

///|
/// Immutable 32-bit IPv4 address.
#derive(Eq, Compare, Hash, @debug.Debug)
pub struct Ipv4Address {
  priv value : UInt32
}

///|
/// Construct an Ipv4Address from a raw big-endian 32-bit unsigned integer.
pub fn Ipv4Address::from_u32(value : UInt32) -> Ipv4Address {
  { value, }
}

///|
/// Return the underlying 32-bit unsigned integer value in host order.
pub fn Ipv4Address::to_u32(self : Ipv4Address) -> UInt32 {
  self.value
}

///|
/// Construct an Ipv4Address from four checked octet integers (`0..=255`).
pub fn Ipv4Address::from_octets(
  a : Int32,
  b : Int32,
  c : Int32,
  d : Int32,
) -> Ipv4Address raise NetAddressError {
  if a < 0 ||
    a > 255 ||
    b < 0 ||
    b > 255 ||
    c < 0 ||
    c > 255 ||
    d < 0 ||
    d > 255 {
    raise net_err(
      "\{a}.\{b}.\{c}.\{d}",
      "octets must be integers from 0 through 255",
    )
  }
  let v = (a.reinterpret_as_uint() << 24) |
    (b.reinterpret_as_uint() << 16) |
    (c.reinterpret_as_uint() << 8) |
    d.reinterpret_as_uint()
  { value: v, }
}

///|
/// Construct an Ipv4Address from exactly 4 big-endian bytes.
pub fn Ipv4Address::from_bytes(
  bytes : BytesView,
) -> Ipv4Address raise NetAddressError {
  if bytes.length() != 4 {
    raise net_err(
      "bytes(len=\{bytes.length()})",
      "IPv4 address requires exactly 4 bytes",
    )
  }
  Ipv4Address::from_bytes_unsafe(bytes)
}

///|
/// Construct an Ipv4Address from 4 big-endian bytes without length checks (aborts if < 4 bytes).
pub fn Ipv4Address::from_bytes_unsafe(bytes : BytesView) -> Ipv4Address {
  let b0 = bytes[0].to_int().reinterpret_as_uint()
  let b1 = bytes[1].to_int().reinterpret_as_uint()
  let b2 = bytes[2].to_int().reinterpret_as_uint()
  let b3 = bytes[3].to_int().reinterpret_as_uint()
  { value: (b0 << 24) | (b1 << 16) | (b2 << 8) | b3, }
}

///|
/// Encode this IPv4 address as 4 big-endian bytes.
pub fn Ipv4Address::to_bytes(self : Ipv4Address) -> Bytes {
  Bytes::makei(4, i => {
    let shift = (3 - i) * 8
    ((self.value >> shift) & 0xffU).reinterpret_as_int().to_byte()
  })
}

///|
/// Return the four octets `(a, b, c, d)` of this IPv4 address.
pub fn Ipv4Address::octets(self : Ipv4Address) -> (Byte, Byte, Byte, Byte) {
  (
    ((self.value >> 24) & 0xffU).reinterpret_as_int().to_byte(),
    ((self.value >> 16) & 0xffU).reinterpret_as_int().to_byte(),
    ((self.value >> 8) & 0xffU).reinterpret_as_int().to_byte(),
    (self.value & 0xffU).reinterpret_as_int().to_byte(),
  )
}

///|
/// Parse a strict dotted-decimal IPv4 address (no leading zeros, four octets `0..=255`).
pub fn Ipv4Address::parse(
  input : StringView,
) -> Ipv4Address raise NetAddressError {
  { value: parse_ipv4_effect(input), }
}

///|
/// Format as canonical dotted-decimal `a.b.c.d`.
pub fn Ipv4Address::to_string(self : Ipv4Address) -> String {
  let a = (self.value >> 24) & 0xffU
  let b = (self.value >> 16) & 0xffU
  let c = (self.value >> 8) & 0xffU
  let d = self.value & 0xffU
  "\{a}.\{b}.\{c}.\{d}"
}

///|
pub impl Show for Ipv4Address with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// IPv4 loopback address `127.0.0.1`.
pub fn Ipv4Address::loopback() -> Ipv4Address {
  { value: 0x7f000001U, }
}

///|
/// IPv4 unspecified address `0.0.0.0`.
pub fn Ipv4Address::unspecified() -> Ipv4Address {
  { value: 0U, }
}

///|
/// IPv4 limited broadcast address `255.255.255.255`.
pub fn Ipv4Address::broadcast() -> Ipv4Address {
  { value: 0xffffffffU, }
}

///|
/// True for `0.0.0.0`.
pub fn Ipv4Address::is_unspecified(self : Ipv4Address) -> Bool {
  self.value == 0U
}

///|
/// True for `127.0.0.0/8`.
pub fn Ipv4Address::is_loopback(self : Ipv4Address) -> Bool {
  self.value >> 24 == 127U
}

///|
/// True for RFC 1918 private-use ranges (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`).
pub fn Ipv4Address::is_private(self : Ipv4Address) -> Bool {
  self.value >> 24 == 10U ||
  ((self.value >> 16) & 0xfff0U) == 0xac10U ||
  self.value >> 16 == 0xc0a8U
}

///|
/// True for IPv4 link-local range `169.254.0.0/16`.
pub fn Ipv4Address::is_link_local(self : Ipv4Address) -> Bool {
  self.value >> 16 == 0xa9feU
}

///|
/// True for IPv4 multicast range `224.0.0.0/4`.
pub fn Ipv4Address::is_multicast(self : Ipv4Address) -> Bool {
  self.value >> 28 == 0xeU
}

///|
/// True for limited broadcast `255.255.255.255`.
pub fn Ipv4Address::is_broadcast(self : Ipv4Address) -> Bool {
  self.value == 0xffffffffU
}

///|
/// True when syntactically unicast (not multicast, unspecified, or limited broadcast).
pub fn Ipv4Address::is_unicast(self : Ipv4Address) -> Bool {
  !self.is_multicast() && !self.is_unspecified() && !self.is_broadcast()
}

///|
/// True for RFC 6598 Shared Address Space / CGNAT `100.64.0.0/10`.
pub fn Ipv4Address::is_cgnat(self : Ipv4Address) -> Bool {
  ((self.value >> 22) & 0x3ffU) == 0x191U
}

///|
/// True for RFC 5737 documentation ranges (`192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`).
pub fn Ipv4Address::is_documentation(self : Ipv4Address) -> Bool {
  let top24 = self.value >> 8
  top24 == 0xc00002U || top24 == 0xc63364U || top24 == 0xcb0071U
}

///|
/// True when the IPv4 address is globally routable (excludes RFC 1918, loopback, link-local,
/// multicast, broadcast, unspecified, CGNAT, documentation, `0.0.0.0/8`, and `240.0.0.0/4`).
pub fn Ipv4Address::is_global(self : Ipv4Address) -> Bool {
  !self.is_unspecified() &&
  !self.is_loopback() &&
  !self.is_private() &&
  !self.is_link_local() &&
  !self.is_multicast() &&
  !self.is_broadcast() &&
  !self.is_cgnat() &&
  !self.is_documentation() &&
  self.value >> 24 != 0U &&
  self.value >> 28 != 0xfU
}

///|
/// Convert this IPv4 address to its IPv4-mapped IPv6 representation (`::ffff:a.b.c.d`).
pub fn Ipv4Address::to_ipv4_mapped(self : Ipv4Address) -> Ipv6Address {
  { hi: 0UL, lo: 0x0000ffff00000000UL | self.value.to_uint64(), zone: None, }
}

// =============================================================================
// Ipv6Address
// =============================================================================

///|
/// Immutable 128-bit IPv6 address with optional zone identifier.
#derive(Eq, Compare, Hash, @debug.Debug)
pub struct Ipv6Address {
  priv hi : UInt64
  priv lo : UInt64
  priv zone : String?
}

///|
/// Construct an Ipv6Address from upper and lower 64-bit halves and optional zone id.
pub fn Ipv6Address::from_u64(
  hi : UInt64,
  lo : UInt64,
  zone? : String,
) -> Ipv6Address {
  { hi, lo, zone, }
}

///|
/// Return the upper 64 bits of this IPv6 address.
pub fn Ipv6Address::hi(self : Ipv6Address) -> UInt64 {
  self.hi
}

///|
/// Return the lower 64 bits of this IPv6 address.
pub fn Ipv6Address::lo(self : Ipv6Address) -> UInt64 {
  self.lo
}

///|
/// Return the optional IPv6 zone identifier (e.g. `"eth0"` or `"2"`).
pub fn Ipv6Address::zone_id(self : Ipv6Address) -> String? {
  self.zone
}

///|
/// Return a copy of this IPv6 address with a new zone identifier.
pub fn Ipv6Address::with_zone(
  self : Ipv6Address,
  zone : String?,
) -> Ipv6Address {
  { hi: self.hi, lo: self.lo, zone, }
}

///|
/// Return a copy of this IPv6 address with any zone identifier cleared.
pub fn Ipv6Address::without_zone(self : Ipv6Address) -> Ipv6Address {
  { hi: self.hi, lo: self.lo, zone: None, }
}

///|
/// Construct an Ipv6Address from eight checked 16-bit segments (`0..=0xffff`).
pub fn Ipv6Address::from_segments(
  s0 : Int32,
  s1 : Int32,
  s2 : Int32,
  s3 : Int32,
  s4 : Int32,
  s5 : Int32,
  s6 : Int32,
  s7 : Int32,
) -> Ipv6Address raise NetAddressError {
  let segs : Array[Int32] = [s0, s1, s2, s3, s4, s5, s6, s7]
  for seg in segs {
    if seg < 0 || seg > 0xffff {
      raise net_err(
        "segment=\{seg}",
        "segments must be integers from 0 through 65535",
      )
    }
  }
  let hi = (s0.to_uint64() << 48) |
    (s1.to_uint64() << 32) |
    (s2.to_uint64() << 16) |
    s3.to_uint64()
  let lo = (s4.to_uint64() << 48) |
    (s5.to_uint64() << 32) |
    (s6.to_uint64() << 16) |
    s7.to_uint64()
  { hi, lo, zone: None, }
}

///|
/// Return the eight 16-bit segments of this IPv6 address.
pub fn Ipv6Address::to_segments(self : Ipv6Address) -> Array[Int32] {
  [
    ((self.hi >> 48) & 0xffffUL).to_int(),
    ((self.hi >> 32) & 0xffffUL).to_int(),
    ((self.hi >> 16) & 0xffffUL).to_int(),
    (self.hi & 0xffffUL).to_int(),
    ((self.lo >> 48) & 0xffffUL).to_int(),
    ((self.lo >> 32) & 0xffffUL).to_int(),
    ((self.lo >> 16) & 0xffffUL).to_int(),
    (self.lo & 0xffffUL).to_int(),
  ]
}

///|
/// Construct an Ipv6Address from exactly 16 big-endian bytes.
pub fn Ipv6Address::from_bytes(
  bytes : BytesView,
) -> Ipv6Address raise NetAddressError {
  if bytes.length() != 16 {
    raise net_err(
      "bytes(len=\{bytes.length()})",
      "IPv6 address requires exactly 16 bytes",
    )
  }
  Ipv6Address::from_bytes_unsafe(bytes)
}

///|
/// Construct an Ipv6Address from 16 big-endian bytes without length checks (aborts if < 16 bytes).
pub fn Ipv6Address::from_bytes_unsafe(bytes : BytesView) -> Ipv6Address {
  let mut hi : UInt64 = 0UL
  let mut lo : UInt64 = 0UL
  for i = 0; i < 8; i = i + 1 {
    hi = (hi << 8) | bytes[i].to_int().to_uint64()
  }
  for i = 8; i < 16; i = i + 1 {
    lo = (lo << 8) | bytes[i].to_int().to_uint64()
  }
  { hi, lo, zone: None, }
}

///|
/// Encode this IPv6 address as 16 big-endian bytes (excluding any zone id).
pub fn Ipv6Address::to_bytes(self : Ipv6Address) -> Bytes {
  Bytes::makei(16, i => {
    if i < 8 {
      let shift = (7 - i) * 8
      ((self.hi >> shift) & 0xffUL).to_int().to_byte()
    } else {
      let shift = (15 - i) * 8
      ((self.lo >> shift) & 0xffUL).to_int().to_byte()
    }
  })
}

///|
/// Return the sixteen numeric octets of this IPv6 address.
pub fn Ipv6Address::to_octets(self : Ipv6Address) -> Array[Byte] {
  let bytes = self.to_bytes()
  let out : Array[Byte] = Array(capacity=16)
  for i = 0; i < 16; i = i + 1 {
    out.push(bytes[i])
  }
  out
}

///|
fn parse_ipv6_raw(
  input : StringView,
  allow_zone : Bool,
) -> Ipv6Address raise NetAddressError {
  let pct = index_of_char(input, 37, 0)
  let (addr_part, zone) = if allow_zone && pct >= 0 {
    let mut z = input[pct + 1:].to_owned()
    if z.length() == 0 ||
      z.iter().any(c => invalid_zone_char(c.to_int().to_uint16())) {
      raise net_err(input.to_owned(), "invalid IPv6 scope identifier")
    }
    let mut all_digits = true
    for i = 0; i < z.length(); i = i + 1 {
      let ch = z.code_unit_at(i)
      if ch < 48 || ch > 57 {
        all_digits = false
        break
      }
    }
    if all_digits {
      let mut n = 0UL
      let mut big = false
      for i = 0; i < z.length(); i = i + 1 {
        n = n * 10UL + (z.code_unit_at(i).to_int() - 48).to_uint64()
        if n > 0xffffffffUL {
          big = true
          break
        }
      }
      if big {
        raise net_err(
          input.to_owned(),
          "scope identifier must be an unsigned 32-bit integer",
        )
      }
      z = n.to_string()
    }
    (input[0:pct], Some(z))
  } else {
    (input, None)
  }
  let segs = parse_ipv6_segments_effect(addr_part)
  let hi = (segs[0].to_uint64() << 48) |
    (segs[1].to_uint64() << 32) |
    (segs[2].to_uint64() << 16) |
    segs[3].to_uint64()
  let lo = (segs[4].to_uint64() << 48) |
    (segs[5].to_uint64() << 32) |
    (segs[6].to_uint64() << 16) |
    segs[7].to_uint64()
  { hi, lo, zone, }
}

///|
/// Parse an IPv6 address (supports RFC 5952 `::` compression and embedded IPv4 tail).
/// Rejects `%zone` suffixes; use `scoped_ipv6_literal_from_string` or `Host::from_string`
/// for scoped IPv6 literals.
pub fn Ipv6Address::parse(
  input : StringView,
) -> Ipv6Address raise NetAddressError {
  parse_ipv6_raw(input, false)
}

///|
/// Format this IPv6 address in RFC 5952 canonical compressed form (including `::ffff:a.b.c.d`
/// for IPv4-mapped addresses and `%zone` when present).
pub fn Ipv6Address::to_string(self : Ipv6Address) -> String {
  let base = if self.is_ipv4_mapped() {
    let v4 = Ipv4Address::from_u32((self.lo & 0xffffffffUL).to_uint())
    "::ffff:\{v4.to_string()}"
  } else {
    let segs = self.to_segments()
    let mut best_start = -1
    let mut best_len = 0
    let mut run_start = -1
    for i = 0; i <= 8; i = i + 1 {
      if i < 8 && segs[i] == 0 {
        if run_start == -1 {
          run_start = i
        }
      } else if run_start != -1 {
        let run_len = i - run_start
        if run_len > best_len {
          best_start = run_start
          best_len = run_len
        }
        run_start = -1
      }
    }
    let buf = StringBuilder()
    if best_len < 2 {
      for i = 0; i < 8; i = i + 1 {
        if i > 0 {
          buf.write_char(':')
        }
        buf.write_string(format_hex_u16(segs[i]))
      }
    } else {
      for i = 0; i < best_start; i = i + 1 {
        if i > 0 {
          buf.write_char(':')
        }
        buf.write_string(format_hex_u16(segs[i]))
      }
      buf.write_string("::")
      let tail_start = best_start + best_len
      for i = tail_start; i < 8; i = i + 1 {
        if i > tail_start {
          buf.write_char(':')
        }
        buf.write_string(format_hex_u16(segs[i]))
      }
    }
    buf.to_string()
  }
  match self.zone {
    Some(z) => "\{base}%\{z}"
    None => base
  }
}

///|
pub impl Show for Ipv6Address with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// IPv6 loopback address `::1`.
pub fn Ipv6Address::loopback() -> Ipv6Address {
  { hi: 0UL, lo: 1UL, zone: None, }
}

///|
/// IPv6 unspecified address `::`.
pub fn Ipv6Address::unspecified() -> Ipv6Address {
  { hi: 0UL, lo: 0UL, zone: None, }
}

///|
/// True for `::`.
pub fn Ipv6Address::is_unspecified(self : Ipv6Address) -> Bool {
  self.hi == 0UL && self.lo == 0UL
}

///|
/// True for `::1`.
pub fn Ipv6Address::is_loopback(self : Ipv6Address) -> Bool {
  self.hi == 0UL && self.lo == 1UL
}

///|
/// True for IPv6 multicast `ff00::/8`.
pub fn Ipv6Address::is_multicast(self : Ipv6Address) -> Bool {
  self.hi >> 56 == 0xffUL
}

///|
/// True when syntactically unicast (not multicast and not unspecified).
pub fn Ipv6Address::is_unicast(self : Ipv6Address) -> Bool {
  !self.is_multicast() && !self.is_unspecified()
}

///|
/// True for IPv6 link-local `fe80::/10`.
pub fn Ipv6Address::is_link_local(self : Ipv6Address) -> Bool {
  ((self.hi >> 48) & 0xffc0UL) == 0xfe80UL
}

///|
/// True for IPv6 unique-local `fc00::/7`.
pub fn Ipv6Address::is_unique_local(self : Ipv6Address) -> Bool {
  ((self.hi >> 56) & 0xfeUL) == 0xfcUL
}

///|
/// True for IPv6 documentation prefix `2001:db8::/32`.
pub fn Ipv6Address::is_documentation(self : Ipv6Address) -> Bool {
  self.hi >> 32 == 0x20010db8UL
}

///|
/// True for IPv4-mapped IPv6 addresses in `::ffff:0:0/96`.
pub fn Ipv6Address::is_ipv4_mapped(self : Ipv6Address) -> Bool {
  self.hi == 0UL && self.lo >> 32 == 0xffffUL
}

///|
/// Extract the embedded IPv4 address if this is an IPv4-mapped IPv6 address.
pub fn Ipv6Address::from_ipv4_mapped(self : Ipv6Address) -> Ipv4Address? {
  if self.is_ipv4_mapped() {
    Some(Ipv4Address::from_u32((self.lo & 0xffffffffUL).to_uint()))
  } else {
    None
  }
}

///|
/// True when the IPv6 address is globally routable.
pub fn Ipv6Address::is_global(self : Ipv6Address) -> Bool {
  if self.is_unspecified() ||
    self.is_loopback() ||
    self.is_multicast() ||
    self.is_link_local() ||
    self.is_unique_local() ||
    self.is_documentation() {
    return false
  }
  match self.from_ipv4_mapped() {
    Some(v4) => v4.is_global()
    None => true
  }
}

// =============================================================================
// IpAddress
// =============================================================================

///|
/// An IPv4 or IPv6 address.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum IpAddress {
  /// An IPv4 address.
  V4(Ipv4Address)
  /// An IPv6 address.
  V6(Ipv6Address)
}

///|
/// Parse an IPv4 or IPv6 address string.
pub fn IpAddress::parse(input : StringView) -> IpAddress raise NetAddressError {
  if index_of_char(input, 58, 0) >= 0 {
    V6(Ipv6Address::parse(input))
  } else {
    V4(Ipv4Address::parse(input))
  }
}

///|
/// Construct an IpAddress from 4 bytes (IPv4) or 16 bytes (IPv6).
pub fn IpAddress::from_bytes(
  bytes : BytesView,
) -> IpAddress raise NetAddressError {
  match bytes.length() {
    4 => V4(Ipv4Address::from_bytes_unsafe(bytes))
    16 => V6(Ipv6Address::from_bytes_unsafe(bytes))
    n =>
      raise net_err(
        "bytes(len=\{n})",
        "IP address requires 4 bytes (IPv4) or 16 bytes (IPv6)",
      )
  }
}

///|
/// Encode this IP address as big-endian bytes (4 bytes for IPv4, 16 bytes for IPv6).
pub fn IpAddress::to_bytes(self : IpAddress) -> Bytes {
  match self {
    V4(v4) => v4.to_bytes()
    V6(v6) => v6.to_bytes()
  }
}

///|
/// Format this IP address in canonical numeric form.
pub fn IpAddress::to_string(self : IpAddress) -> String {
  match self {
    V4(v4) => v4.to_string()
    V6(v6) => v6.to_string()
  }
}

///|
pub impl Show for IpAddress with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Return the IP family of this address.
pub fn IpAddress::family(self : IpAddress) -> IpFamily {
  match self {
    V4(_) => IPv4
    V6(_) => IPv6
  }
}

///|
/// Return the bit width of this IP address (32 or 128).
pub fn IpAddress::width(self : IpAddress) -> Int32 {
  match self {
    V4(_) => 32
    V6(_) => 128
  }
}

///|
/// Fold an IpAddress by its numeric version.
pub fn[A] IpAddress::match_ip(
  self : IpAddress,
  on_ipv4~ : (Ipv4Address) -> A,
  on_ipv6~ : (Ipv6Address) -> A,
) -> A {
  match self {
    V4(v4) => on_ipv4(v4)
    V6(v6) => on_ipv6(v6)
  }
}

///|
/// True if this address is IPv4.
pub fn IpAddress::is_v4(self : IpAddress) -> Bool {
  self is V4(_)
}

///|
/// True if this address is IPv6.
pub fn IpAddress::is_v6(self : IpAddress) -> Bool {
  self is V6(_)
}

///|
/// True if this address belongs to the given IP family.
pub fn IpAddress::is_family(self : IpAddress, family : IpFamily) -> Bool {
  self.family() == family
}

///|
/// True for `0.0.0.0` or `::`.
pub fn IpAddress::is_unspecified(self : IpAddress) -> Bool {
  match self {
    V4(v4) => v4.is_unspecified()
    V6(v6) => v6.is_unspecified()
  }
}

///|
/// True for IPv4 `127.0.0.0/8` or IPv6 `::1`.
pub fn IpAddress::is_loopback(self : IpAddress) -> Bool {
  match self {
    V4(v4) => v4.is_loopback()
    V6(v6) => v6.is_loopback()
  }
}

///|
/// True for IPv4 `224.0.0.0/4` or IPv6 `ff00::/8`.
pub fn IpAddress::is_multicast(self : IpAddress) -> Bool {
  match self {
    V4(v4) => v4.is_multicast()
    V6(v6) => v6.is_multicast()
  }
}

///|
/// True for IPv4 limited broadcast `255.255.255.255` (always false for IPv6).
pub fn IpAddress::is_broadcast(self : IpAddress) -> Bool {
  match self {
    V4(v4) => v4.is_broadcast()
    V6(_) => false
  }
}

///|
/// True when syntactically unicast.
pub fn IpAddress::is_unicast(self : IpAddress) -> Bool {
  match self {
    V4(v4) => v4.is_unicast()
    V6(v6) => v6.is_unicast()
  }
}

///|
/// True for IPv4 `169.254.0.0/16` or IPv6 `fe80::/10`.
pub fn IpAddress::is_link_local(self : IpAddress) -> Bool {
  match self {
    V4(v4) => v4.is_link_local()
    V6(v6) => v6.is_link_local()
  }
}

///|
/// True for IPv4 RFC 1918 private addresses (false for IPv6).
pub fn IpAddress::is_private(self : IpAddress) -> Bool {
  match self {
    V4(v4) => v4.is_private()
    V6(_) => false
  }
}

///|
/// True for IPv6 unique-local `fc00::/7` (false for IPv4).
pub fn IpAddress::is_unique_local(self : IpAddress) -> Bool {
  match self {
    V4(_) => false
    V6(v6) => v6.is_unique_local()
  }
}

///|
/// True when globally routable.
pub fn IpAddress::is_global(self : IpAddress) -> Bool {
  match self {
    V4(v4) => v4.is_global()
    V6(v6) => v6.is_global()
  }
}

///|
/// True when this is an IPv4-mapped IPv6 address.
pub fn IpAddress::is_ipv4_mapped(self : IpAddress) -> Bool {
  match self {
    V4(_) => false
    V6(v6) => v6.is_ipv4_mapped()
  }
}

///|
/// Convert IPv4-mapped IPv6 addresses to their canonical IPv4 form; return others unchanged.
pub fn IpAddress::to_canonical(self : IpAddress) -> IpAddress {
  match self {
    V4(_) => self
    V6(v6) =>
      match v6.from_ipv4_mapped() {
        Some(v4) => V4(v4)
        None => self
      }
  }
}

///|
/// Compare two IP addresses (V4 sorts before V6; numeric order within family).
pub fn IpAddress::compare_addr(self : IpAddress, other : IpAddress) -> Int32 {
  Compare::compare(self, other)
}

///|
/// Check structural equality of two IP addresses.
pub fn IpAddress::equals(self : IpAddress, other : IpAddress) -> Bool {
  self == other
}

// =============================================================================
// MacAddress
// =============================================================================

///|
/// Immutable 48-bit IEEE 802 MAC address.
#derive(Eq, Compare, Hash, @debug.Debug)
pub struct MacAddress {
  priv b0 : Byte
  priv b1 : Byte
  priv b2 : Byte
  priv b3 : Byte
  priv b4 : Byte
  priv b5 : Byte
}

///|
/// Construct a MacAddress from six checked octet integers (`0..=255`).
pub fn MacAddress::from_octets(
  b0 : Int32,
  b1 : Int32,
  b2 : Int32,
  b3 : Int32,
  b4 : Int32,
  b5 : Int32,
) -> MacAddress raise NetAddressError {
  let octs : Array[Int32] = [b0, b1, b2, b3, b4, b5]
  for o in octs {
    if o < 0 || o > 255 {
      raise net_err("octet=\{o}", "octets must be integers from 0 through 255")
    }
  }
  {
    b0: b0.to_byte(),
    b1: b1.to_byte(),
    b2: b2.to_byte(),
    b3: b3.to_byte(),
    b4: b4.to_byte(),
    b5: b5.to_byte(),
  }
}

///|
/// Construct a MacAddress from exactly 6 bytes.
pub fn MacAddress::from_bytes(
  bytes : BytesView,
) -> MacAddress raise NetAddressError {
  if bytes.length() != 6 {
    raise net_err(
      "bytes(len=\{bytes.length()})",
      "MAC address requires exactly 6 bytes",
    )
  }
  {
    b0: bytes[0],
    b1: bytes[1],
    b2: bytes[2],
    b3: bytes[3],
    b4: bytes[4],
    b5: bytes[5],
  }
}

///|
/// Encode this MAC address as 6 bytes.
pub fn MacAddress::to_bytes(self : MacAddress) -> Bytes {
  Bytes::makei(6, i => {
    match i {
      0 => self.b0
      1 => self.b1
      2 => self.b2
      3 => self.b3
      4 => self.b4
      _ => self.b5
    }
  })
}

///|
/// Return the six octets of this MAC address.
pub fn MacAddress::octets(self : MacAddress) -> Array[Byte] {
  [self.b0, self.b1, self.b2, self.b3, self.b4, self.b5]
}

///|
/// Parse a MAC address formatted as six colon-separated hex octets (`aa:bb:cc:dd:ee:ff`).
pub fn MacAddress::parse(
  input : StringView,
) -> MacAddress raise NetAddressError {
  let mut ok = input.length() == 17
  if ok {
    for i = 0; i < 17; i = i + 1 {
      let ch = input.code_unit_at(i)
      let good = if i % 3 == 2 { ch == 58 } else { hex_digit_value(ch) >= 0 }
      if !good {
        ok = false
        break
      }
    }
  }
  if !ok {
    raise net_err(
      input.to_owned(),
      "expected six two-digit hexadecimal octets separated by colons",
    )
  }
  let octs : Array[Byte] = Array(capacity=6)
  for i = 0; i < 6; i = i + 1 {
    let hi = hex_digit_value(input.code_unit_at(i * 3))
    let lo = hex_digit_value(input.code_unit_at(i * 3 + 1))
    octs.push(((hi << 4) | lo).to_byte())
  }
  {
    b0: octs[0],
    b1: octs[1],
    b2: octs[2],
    b3: octs[3],
    b4: octs[4],
    b5: octs[5],
  }
}

///|
/// Format as six lowercase colon-separated hex octets (`xx:xx:xx:xx:xx:xx`).
pub fn MacAddress::to_string(self : MacAddress) -> String {
  "\{format_hex_byte(self.b0)}:\{format_hex_byte(self.b1)}:\{format_hex_byte(self.b2)}:\{format_hex_byte(self.b3)}:\{format_hex_byte(self.b4)}:\{format_hex_byte(self.b5)}"
}

///|
pub impl Show for MacAddress with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// True when the MAC address is `ff:ff:ff:ff:ff:ff`.
pub fn MacAddress::is_broadcast(self : MacAddress) -> Bool {
  self.b0 == b'\xff' &&
  self.b1 == b'\xff' &&
  self.b2 == b'\xff' &&
  self.b3 == b'\xff' &&
  self.b4 == b'\xff' &&
  self.b5 == b'\xff'
}

///|
/// True when the IEEE group-address (multicast) bit is set.
pub fn MacAddress::is_multicast(self : MacAddress) -> Bool {
  (self.b0.to_int() & 1) != 0
}

///|
/// True when the IEEE group-address bit is clear.
pub fn MacAddress::is_unicast(self : MacAddress) -> Bool {
  (self.b0.to_int() & 1) == 0
}

///|
/// True when the IEEE local-administration bit is set.
pub fn MacAddress::is_locally_administered(self : MacAddress) -> Bool {
  (self.b0.to_int() & 2) != 0
}

///|
/// True when the IEEE local-administration bit is clear.
pub fn MacAddress::is_universally_administered(self : MacAddress) -> Bool {
  (self.b0.to_int() & 2) == 0
}

// =============================================================================
// InetAddressV4, InetAddressV6, InetAddress, UnixPathAddress, NetSocketAddress
// =============================================================================

///|
/// Checked IPv4 socket endpoint (IPv4 address + port `0..=65535`).
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) struct InetAddressV4 {
  address : Ipv4Address
  port : Int32
}

///|
/// Construct a checked IPv4 internet address.
pub fn InetAddressV4::make(
  address : Ipv4Address,
  port : Int32,
) -> InetAddressV4 raise NetAddressError {
  if port < 0 || port > 65535 {
    raise net_err(
      "\{address}:\{port}",
      "port must be an integer from 0 through 65535",
    )
  }
  { address, port, }
}

///|
/// Format as `a.b.c.d:port`.
pub fn InetAddressV4::to_string(self : InetAddressV4) -> String {
  "\{self.address.to_string()}:\{self.port}"
}

///|
pub impl Show for InetAddressV4 with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Checked IPv6 socket endpoint (IPv6 address + port `0..=65535` + numeric scope ID).
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) struct InetAddressV6 {
  address : Ipv6Address
  port : Int32
  scope_id : UInt32
}

///|
/// Construct a checked IPv6 internet address with an optional numeric scope ID (default `0U`).
pub fn InetAddressV6::make(
  address : Ipv6Address,
  port : Int32,
  scope_id~ : UInt32 = 0U,
) -> InetAddressV6 raise NetAddressError {
  if port < 0 || port > 65535 {
    raise net_err(
      "[\{address}]:\{port}",
      "port must be an integer from 0 through 65535",
    )
  }
  { address: address.without_zone(), port, scope_id, }
}

///|
/// Format the host portion of this IPv6 internet address (without brackets or port),
/// appending `%scope_id` when `scope_id != 0`.
pub fn InetAddressV6::format_host(self : InetAddressV6) -> String {
  let base = self.address.without_zone().to_string()
  if self.scope_id != 0U {
    "\{base}%\{self.scope_id}"
  } else {
    base
  }
}

///|
/// Format as `[addr]:port` (or `[addr%scope_id]:port`).
pub fn InetAddressV6::to_string(self : InetAddressV6) -> String {
  "[\{self.format_host()}]:\{self.port}"
}

///|
pub impl Show for InetAddressV6 with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Resolved IPv4 or IPv6 internet socket endpoint.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum InetAddress {
  /// IPv4 endpoint.
  V4(InetAddressV4)
  /// IPv6 endpoint.
  V6(InetAddressV6)
}

///|
/// Construct a checked InetAddress from an IpAddress and port.
pub fn InetAddress::make(
  address : IpAddress,
  port : Int32,
) -> InetAddress raise NetAddressError {
  match address {
    V4(v4) => V4(InetAddressV4::make(v4, port))
    V6(v6) =>
      match v6.zone_id() {
        Some(z) =>
          match parse_uint_decimal(z[:]) {
            Some(sid) => V6(InetAddressV6::make(v6, port, scope_id=sid))
            None =>
              raise net_err(
                v6.to_string(),
                "IPv6 scope identifier must be a numeric unsigned 32-bit integer",
              )
          }
        None => V6(InetAddressV6::make(v6, port))
      }
  }
}

///|
/// Construct a checked InetAddress from a numeric IP string and port.
pub fn InetAddress::from_ip_string(
  ip : StringView,
  port : Int32,
) -> InetAddress raise NetAddressError {
  InetAddress::make(IpAddress::parse(ip), port)
}

///|
/// Parse an unbracketed numeric host (optionally with `%zone` resolved through `scope_ids`) and port.
pub fn InetAddress::from_host_string(
  host : StringView,
  port : Int32,
  scope_ids? : Map[String, UInt32],
) -> InetAddress raise NetAddressError {
  let mut text = host.to_owned()
  let pct = index_of_char(host, 37, 0)
  if pct >= 0 {
    let zone = host[pct + 1:]
    if zone.length() == 0 || index_of_char(zone, 37, 0) >= 0 {
      raise net_err(host.to_owned(), "invalid IPv6 scope identifier")
    }
    if !is_ascii_digits(zone) {
      let scope_id = match scope_ids {
        Some(m) => m.get(zone.to_owned())
        None => None
      }
      guard scope_id is Some(sid) else {
        raise net_err(
          host.to_owned(),
          "unknown IPv6 interface: \{zone.to_owned()}",
        )
      }
      text = "\{host[0:pct]}%\{sid}"
    }
  }
  if text.contains(":") {
    InetAddress::parse("[\{text}]:\{port}")
  } else {
    InetAddress::parse("\{text}:\{port}")
  }
}

///|
fn is_ascii_digits(s : StringView) -> Bool {
  s.length() > 0 && s.iter().all(c => c >= '0' && c <= '9')
}

///|
/// Value of an all-digit string, saturating at 2^53 (JavaScript `Number` of
/// the text for every value that matters to the range checks).
fn ascii_digits_value(s : StringView) -> UInt64 {
  let mut n = 0UL
  for c in s {
    n = n * 10UL + (c.to_int() - 48).to_uint64()
    if n > 9007199254740992UL {
      return 9007199254740992UL
    }
  }
  n
}

///|
/// Effect's port text check (`/^(0|[1-9]\d*)$/`), returning the value
/// (saturated, so out-of-range ports fail the later range check).
fn unpadded_port_text(
  input : StringView,
  text : StringView,
) -> Int32 raise NetAddressError {
  if !is_ascii_digits(text) || (text.length() > 1 && text.code_unit_at(0) == 48) {
    raise net_err(input.to_owned(), "port must be an unpadded decimal integer")
  }
  let v = ascii_digits_value(text)
  if v > 0x7fffffffUL {
    0x7fffffff
  } else {
    v.to_int()
  }
}

///|
/// Parse `IPv4:port`, `[IPv6]:port`, or `[IPv6%scopeId]:port` without DNS
/// resolution, with Effect's checks and messages in Effect's order.
pub fn InetAddress::parse(
  input : StringView,
) -> InetAddress raise NetAddressError {
  let len = input.length()
  let bracketed = len > 0 && input.code_unit_at(0) == 91
  let mut scope_id = 0U
  let (host, port_text) = if bracketed {
    let close = index_of_char(input, 93, 0)
    if close < 0 ||
      close + 1 >= len ||
      input.code_unit_at(close + 1) != 58 ||
      index_of_char(input, 93, close + 1) >= 0 {
      raise net_err(input.to_owned(), "expected [IPv6]:port")
    }
    let mut h = input[1:close]
    let pct = index_of_char(h, 37, 0)
    if pct >= 0 {
      let scope_text = h[pct + 1:]
      if index_of_char(scope_text, 37, 0) >= 0 || !is_ascii_digits(scope_text) {
        raise net_err(input.to_owned(), "scope identifier must be decimal")
      }
      let v = ascii_digits_value(scope_text)
      if v > 0xffffffffUL {
        raise net_err(
          input.to_owned(),
          "scope identifier must be an unsigned 32-bit integer",
        )
      }
      scope_id = v.to_uint()
      h = h[0:pct]
    }
    (h, input[close + 2:])
  } else {
    let sep = last_index_of_char(input, 58)
    if sep < 0 {
      raise net_err(input.to_owned(), "expected host:port or [IPv6]:port")
    }
    if index_of_char(input, 58, 0) != sep {
      raise net_err(input.to_owned(), "IPv6 addresses must be bracketed")
    }
    (input[0:sep], input[sep + 1:])
  }
  let port = unpadded_port_text(input, port_text)
  let ip = IpAddress::parse(host)
  match (bracketed, ip) {
    (true, V6(v6)) => V6(InetAddressV6::make(v6, port, scope_id~))
    (false, V4(v4)) => V4(InetAddressV4::make(v4, port))
    _ => raise net_err(input.to_owned(), "only IPv6 addresses use brackets")
  }
}

///|
/// Return the underlying IP address of this internet endpoint.
pub fn InetAddress::address(self : InetAddress) -> IpAddress {
  match self {
    V4(i4) => V4(i4.address)
    V6(i6) => V6(i6.address)
  }
}

///|
/// Return the TCP/UDP port number (`0..=65535`).
pub fn InetAddress::port(self : InetAddress) -> Int32 {
  match self {
    V4(i4) => i4.port
    V6(i6) => i6.port
  }
}

///|
/// Return the IP family of this internet endpoint.
pub fn InetAddress::family(self : InetAddress) -> IpFamily {
  match self {
    V4(_) => IPv4
    V6(_) => IPv6
  }
}

///|
/// Convert IPv4-mapped IPv6 internet addresses to IPv4, retaining the port.
pub fn InetAddress::to_canonical(self : InetAddress) -> InetAddress {
  match self {
    V4(_) => self
    V6(i6) =>
      match i6.address.from_ipv4_mapped() {
        Some(v4) => V4({ address: v4, port: i6.port, })
        None => self
      }
  }
}

///|
/// Format the numeric host without brackets or port, keeping nonzero IPv6 `%scope_id`.
pub fn InetAddress::format_host(self : InetAddress) -> String {
  match self {
    V4(i4) => i4.address.to_string()
    V6(i6) => i6.format_host()
  }
}

///|
/// Format the host for a native socket API, resolving IPv6 scope IDs to interface names on non-win32 platforms.
pub fn InetAddress::format_native_host(
  self : InetAddress,
  scope_ids : Map[String, UInt32],
  platform? : String,
) -> String {
  let is_win32 = match platform {
    Some(p) => p == "win32"
    None => false
  }
  match self {
    V6(i6) if !is_win32 && i6.scope_id != 0U => {
      for entry in scope_ids {
        let (name, sid) = entry
        if sid == i6.scope_id {
          return "\{i6.address.without_zone().to_string()}%\{name}"
        }
      }
      self.format_host()
    }
    _ => self.format_host()
  }
}

///|
/// Convert to the Wave-1 SocketAddress representation (`host` + `port`).
pub fn InetAddress::to_socket_address(self : InetAddress) -> SocketAddress {
  SocketAddress::make(self.format_host(), self.port())
}

///|
/// Format as `IPv4:port` or `[IPv6]:port`.
pub fn InetAddress::to_string(self : InetAddress) -> String {
  match self {
    V4(i4) => i4.to_string()
    V6(i6) => i6.to_string()
  }
}

///|
pub impl Show for InetAddress with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Unix-domain filesystem socket path address.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) struct UnixPathAddress {
  path : String
}

///|
/// Construct a UnixPathAddress without normalizing its opaque path.
pub fn UnixPathAddress::make(path : String) -> UnixPathAddress {
  { path, }
}

///|
/// Format as `unix://<path>` display string.
pub fn UnixPathAddress::format_unix_path(self : UnixPathAddress) -> String {
  "unix://\{self.path}"
}

///|
/// Format as the raw filesystem path.
pub fn UnixPathAddress::to_string(self : UnixPathAddress) -> String {
  self.path
}

///|
pub impl Show for UnixPathAddress with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Portable socket address: either an Internet endpoint (`InetAddress`) or a Unix-domain path (`UnixPathAddress`).
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum NetSocketAddress {
  /// IPv4 or IPv6 socket endpoint.
  Inet(InetAddress)
  /// Unix-domain socket path.
  Unix(UnixPathAddress)
}

///|
/// Parse a socket address string (`unix://...` or `IPv4:port` / `[IPv6]:port`).
pub fn NetSocketAddress::from_string(
  input : StringView,
) -> NetSocketAddress raise NetAddressError {
  if input.has_prefix("unix://") {
    Unix(UnixPathAddress::make(input[7:].to_owned()))
  } else {
    Inet(InetAddress::parse(input))
  }
}

///|
/// Format this socket address for human-readable output.
pub fn NetSocketAddress::to_string(self : NetSocketAddress) -> String {
  match self {
    Inet(inet) => inet.to_string()
    Unix(u) => u.to_string()
  }
}

///|
pub impl Show for NetSocketAddress with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Format this socket address as a URL display string (`scheme://host[:port]` or `unix://path`).
pub fn NetSocketAddress::format_url(
  self : NetSocketAddress,
  scheme~ : String = "http",
) -> String raise NetAddressError {
  match self {
    Unix(u) => u.format_unix_path()
    Inet(V6(i6)) if i6.scope_id != 0U =>
      raise net_err(
        i6.to_string(),
        "scoped IPv6 addresses are not supported by WHATWG URLs",
      )
    Inet(inet) => {
      let omit_port = (scheme == "http" && inet.port() == 80) ||
        (scheme == "https" && inet.port() == 443) ||
        (scheme == "ws" && inet.port() == 80) ||
        (scheme == "wss" && inet.port() == 443)
      if omit_port {
        let host = whatwg_url_host(inet.address())
        "\{scheme}://\{host}"
      } else {
        "\{scheme}://\{whatwg_url_host(inet.address())}:\{inet.port()}"
      }
    }
  }
}

///|
/// Network interface address metadata used to map interface names to IPv6 scope IDs.
#derive(Eq, @debug.Debug)
pub(all) struct NetworkInterfaceAddress {
  family : IpFamily
  scope_id : UInt32?
}

// =============================================================================
// Effect NetAddress-compatible top-level helpers
// =============================================================================

///|
/// Return the bit width of an IpAddress (32 for IPv4, 128 for IPv6).
pub fn width(address : IpAddress) -> Int32 {
  address.width()
}

///|
/// Return the IpFamily of an IpAddress.
pub fn family_of(address : IpAddress) -> IpFamily {
  address.family()
}

///|
/// Check whether an IpAddress belongs to the given IpFamily.
pub fn is_family(address : IpAddress, family : IpFamily) -> Bool {
  address.is_family(family)
}

///|
/// Compare two IpAddresses numerically (IPv4 before IPv6).
pub fn compare_ip(a : IpAddress, b : IpAddress) -> Int32 {
  Compare::compare(a, b)
}

///|
/// Check equality of two IpAddresses.
pub fn equals_ip(a : IpAddress, b : IpAddress) -> Bool {
  a == b
}

///|
/// Encode an IpAddress into big-endian bytes (4 bytes for IPv4, 16 bytes for IPv6).
pub fn to_bytes(address : IpAddress) -> Bytes {
  address.to_bytes()
}

///|
/// Decode an IpAddress from 4 (IPv4) or 16 (IPv6) big-endian bytes.
pub fn from_bytes(bytes : BytesView) -> IpAddress raise NetAddressError {
  IpAddress::from_bytes(bytes)
}

///|
/// Construct an Ipv4Address from 4 big-endian bytes without checking length.
pub fn ipv4_from_bytes_unsafe(bytes : BytesView) -> Ipv4Address {
  Ipv4Address::from_bytes_unsafe(bytes)
}

///|
/// Construct an Ipv6Address from 16 big-endian bytes without checking length.
pub fn ipv6_from_bytes_unsafe(bytes : BytesView) -> Ipv6Address {
  Ipv6Address::from_bytes_unsafe(bytes)
}

///|
/// IPv4 loopback address `127.0.0.1`.
pub fn ipv4_loopback() -> Ipv4Address {
  Ipv4Address::loopback()
}

///|
/// IPv6 loopback address `::1`.
pub fn ipv6_loopback() -> Ipv6Address {
  Ipv6Address::loopback()
}

///|
/// Both loopback addresses `(127.0.0.1, ::1)`.
pub fn loopback_addresses() -> (Ipv4Address, Ipv6Address) {
  (Ipv4Address::loopback(), Ipv6Address::loopback())
}

///|
/// IPv4 unspecified address `0.0.0.0`.
pub fn ipv4_unspecified() -> Ipv4Address {
  Ipv4Address::unspecified()
}

///|
/// IPv6 unspecified address `::`.
pub fn ipv6_unspecified() -> Ipv6Address {
  Ipv6Address::unspecified()
}

///|
/// IPv4 limited broadcast address `255.255.255.255`.
pub fn ipv4_broadcast() -> Ipv4Address {
  Ipv4Address::broadcast()
}

///|
/// Construct a checked IPv4 address from four octets.
pub fn ipv4_from_octets(
  a : Int32,
  b : Int32,
  c : Int32,
  d : Int32,
) -> Ipv4Address raise NetAddressError {
  Ipv4Address::from_octets(a, b, c, d)
}

///|
/// Construct a checked IPv6 address from eight 16-bit segments.
pub fn ipv6_from_segments(
  s0 : Int32,
  s1 : Int32,
  s2 : Int32,
  s3 : Int32,
  s4 : Int32,
  s5 : Int32,
  s6 : Int32,
  s7 : Int32,
) -> Ipv6Address raise NetAddressError {
  Ipv6Address::from_segments(s0, s1, s2, s3, s4, s5, s6, s7)
}

///|
/// Construct a checked MAC address from six octets.
pub fn mac_address_from_octets(
  b0 : Int32,
  b1 : Int32,
  b2 : Int32,
  b3 : Int32,
  b4 : Int32,
  b5 : Int32,
) -> MacAddress raise NetAddressError {
  MacAddress::from_octets(b0, b1, b2, b3, b4, b5)
}

///|
/// Parse a MAC address from a string.
pub fn mac_address_from_string(
  input : StringView,
) -> MacAddress raise NetAddressError {
  MacAddress::parse(input)
}

///|
/// Parse an IPv4 address from a string.
pub fn ipv4_from_string(
  input : StringView,
) -> Ipv4Address raise NetAddressError {
  Ipv4Address::parse(input)
}

///|
/// Parse an IPv6 address from a string.
pub fn ipv6_from_string(
  input : StringView,
) -> Ipv6Address raise NetAddressError {
  Ipv6Address::parse(input)
}

///|
/// Parse an IPv4 or IPv6 address from a string.
pub fn ip_from_string(input : StringView) -> IpAddress raise NetAddressError {
  IpAddress::parse(input)
}

///|
/// Parse an IPv6 address literal that must include a `%zone` identifier.
pub fn scoped_ipv6_literal_from_string(
  input : StringView,
) -> Ipv6Address raise NetAddressError {
  if index_of_char(input, 37, 0) < 0 {
    raise net_err(input.to_owned(), "expected an IPv6 zone")
  }
  parse_ipv6_raw(input, true)
}

///|
/// Return the four octets of an IPv4 address.
pub fn ipv4_to_octets(addr : Ipv4Address) -> (Byte, Byte, Byte, Byte) {
  addr.octets()
}

///|
/// Return the eight 16-bit segments of an IPv6 address.
pub fn ipv6_to_segments(addr : Ipv6Address) -> Array[Int32] {
  addr.to_segments()
}

///|
/// Return the sixteen octets of an IPv6 address.
pub fn ipv6_to_octets(addr : Ipv6Address) -> Array[Byte] {
  addr.to_octets()
}

///|
/// Return the six octets of a MAC address.
pub fn mac_address_to_octets(mac : MacAddress) -> Array[Byte] {
  mac.octets()
}

///|
/// Format a MAC address as lowercase colon-separated hex.
pub fn format_mac_address(mac : MacAddress) -> String {
  mac.to_string()
}

///|
/// Format an IP address in canonical numeric form.
pub fn format_ip(addr : IpAddress) -> String {
  addr.to_string()
}

///|
/// Format an IP address as a URL authority host (brackets IPv6).
pub fn format_url_host(addr : IpAddress) -> String {
  match addr {
    V4(v4) => v4.to_string()
    V6(v6) => "[\{v6.without_zone().to_string()}]"
  }
}

///|
/// Format a hostname or numeric IP string for a URL authority host (brackets unbracketed IPv6).
pub fn format_url_host_string(host : StringView) -> String {
  if index_of_char(host, 58, 0) >= 0 && !host.has_prefix("[") {
    "[\{host.to_owned()}]"
  } else {
    host.to_owned()
  }
}

///|
/// Format an InetAddress as `IPv4:port` or `[IPv6]:port`.
pub fn format_inet(inet : InetAddress) -> String {
  inet.to_string()
}

///|
/// Format a UnixPathAddress as `unix://path`.
pub fn format_unix_path(u : UnixPathAddress) -> String {
  u.format_unix_path()
}

///|
/// Format a NetSocketAddress for human-readable display.
pub fn format_socket_address(addr : NetSocketAddress) -> String {
  addr.to_string()
}

///|
/// Format a NetSocketAddress as a URL display string.
pub fn format_url(
  addr : NetSocketAddress,
  scheme~ : String = "http",
) -> String raise NetAddressError {
  addr.format_url(scheme~)
}

///|
/// Construct a checked IPv4 InetAddressV4.
pub fn inet_address_v4(
  address : Ipv4Address,
  port : Int32,
) -> InetAddressV4 raise NetAddressError {
  InetAddressV4::make(address, port)
}

///|
/// Construct a checked IPv6 InetAddressV6.
pub fn inet_address_v6(
  address : Ipv6Address,
  port : Int32,
  scope_id~ : UInt32 = 0U,
) -> InetAddressV6 raise NetAddressError {
  InetAddressV6::make(address, port, scope_id~)
}

///|
/// Construct a checked InetAddress from an IpAddress and port.
pub fn inet_address(
  address : IpAddress,
  port : Int32,
) -> InetAddress raise NetAddressError {
  InetAddress::make(address, port)
}

///|
/// Construct a checked InetAddress from a numeric IP string and port.
pub fn inet_address_from_ip_string(
  ip : StringView,
  port : Int32,
) -> InetAddress raise NetAddressError {
  InetAddress::from_ip_string(ip, port)
}

///|
/// Construct a checked InetAddress from an unbracketed numeric host (optionally with `%zone`) and port.
pub fn inet_address_from_host_string(
  host : StringView,
  port : Int32,
  scope_ids? : Map[String, UInt32],
) -> InetAddress raise NetAddressError {
  InetAddress::from_host_string(host, port, scope_ids?)
}

///|
/// Parse an InetAddress from `IPv4:port` or `[IPv6]:port`.
pub fn inet_address_from_string(
  input : StringView,
) -> InetAddress raise NetAddressError {
  InetAddress::parse(input)
}

///|
/// Construct a UnixPathAddress from a path string.
pub fn unix_path_address(path : String) -> UnixPathAddress {
  UnixPathAddress::make(path)
}

///|
/// Extract the first positive IPv6 scope ID from a slice of NetworkInterfaceAddress entries.
pub fn scope_id_from_interface(
  addresses : ArrayView[NetworkInterfaceAddress],
) -> UInt32? {
  for addr in addresses {
    if addr.family == IPv6 {
      match addr.scope_id {
        Some(sid) if sid > 0U => return Some(sid)
        _ => ()
      }
    }
  }
  None
}

///|
/// Build a map from interface names to IPv6 scope IDs from supplied interface entries.
pub fn scope_ids_from_interfaces(
  interfaces : ArrayView[(String, ArrayView[NetworkInterfaceAddress])],
) -> Map[String, UInt32] {
  let out : Map[String, UInt32] = Map([])
  for entry in interfaces {
    let (name, addrs) = entry
    match scope_id_from_interface(addrs) {
      Some(sid) => out[name] = sid
      None => ()
    }
  }
  out
}

///|
/// Flexible input accepted by `ipv4_from_input` (Effect `NetAddress.Ipv4AddressInput`).
#derive(Eq, @debug.Debug)
pub(all) enum Ipv4AddressInput {
  Address(Ipv4Address)
  Text(String)
  Octets(Int32, Int32, Int32, Int32)
  RawBytes(Bytes)
}

///|
/// Flexible input accepted by `ipv6_from_input` (Effect `NetAddress.Ipv6AddressInput`).
#derive(Eq, @debug.Debug)
pub(all) enum Ipv6AddressInput {
  Address(Ipv6Address)
  Text(String)
  Segments(Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32)
  RawBytes(Bytes)
}

///|
/// Flexible input accepted by `ip_from_input` (Effect `NetAddress.IpAddressInput`).
#derive(Eq, @debug.Debug)
pub(all) enum IpAddressInput {
  Address(IpAddress)
  V4(Ipv4AddressInput)
  V6(Ipv6AddressInput)
  Text(String)
  RawBytes(Bytes)
}

///|
/// Flexible input accepted by `scoped_ipv6_literal_from_input`
/// (Effect `NetAddress.ScopedIpv6LiteralInput`).
#derive(Eq, @debug.Debug)
pub(all) enum ScopedIpv6LiteralInput {
  Address(Ipv6Address)
  Text(String)
}

///|
/// Flexible input accepted by `mac_address_from_input`
/// (Effect `NetAddress.MacAddressInput`).
#derive(Eq, @debug.Debug)
pub(all) enum MacAddressInput {
  Address(MacAddress)
  Text(String)
  Octets(Int32, Int32, Int32, Int32, Int32, Int32)
  RawBytes(Bytes)
}

///|
/// Flexible input accepted by `inet_address_from_input`
/// (Effect `NetAddress.InetAddressInput`).
#derive(Eq, @debug.Debug)
pub(all) enum InetAddressInput {
  Address(InetAddress)
  Text(String)
  Parts(address~ : IpAddressInput, port~ : Int32, scope_id~ : UInt32?)
}

///|
/// Flexible input accepted by `socket_address_from_input`
/// (Effect `NetAddress.SocketAddress.Input`).
#derive(Eq, @debug.Debug)
pub(all) enum NetSocketAddressInput {
  Socket(NetSocketAddress)
  Inet(InetAddressInput)
  UnixPath(String)
  Text(String)
}

///|
/// Address target accepted by `to_url`: either a bare `IpAddress` or an
/// `InetAddress` with a port (Effect `NetAddress.toUrl`).
#derive(Eq, @debug.Debug)
pub(all) enum UrlTarget {
  Ip(IpAddress)
  Inet(InetAddress)
}

///|
/// Convert a `MacAddressInput` into a `MacAddress` (Effect `NetAddress.macAddressFromInput`).
pub fn mac_address_from_input(
  input : MacAddressInput,
) -> MacAddress raise NetAddressError {
  match input {
    Address(mac) => mac
    Text(s) => MacAddress::parse(s[:])
    Octets(b0, b1, b2, b3, b4, b5) =>
      MacAddress::from_octets(b0, b1, b2, b3, b4, b5)
    RawBytes(bs) => MacAddress::from_bytes(bs[:])
  }
}

///|
/// Convert a trusted `MacAddressInput` into a `MacAddress`, aborting on invalid input
/// (Effect `NetAddress.macAddressFromInputUnsafe`).
pub fn mac_address_from_input_unsafe(input : MacAddressInput) -> MacAddress {
  mac_address_from_input(input) catch {
    err => abort(err.message())
  }
}

///|
/// Convert an `Ipv4AddressInput` into an `Ipv4Address` (Effect `NetAddress.ipv4FromInput`).
pub fn ipv4_from_input(
  input : Ipv4AddressInput,
) -> Ipv4Address raise NetAddressError {
  match input {
    Address(v4) => v4
    Text(s) => Ipv4Address::parse(s[:])
    Octets(a, b, c, d) => Ipv4Address::from_octets(a, b, c, d)
    RawBytes(bs) => Ipv4Address::from_bytes(bs[:])
  }
}

///|
/// Convert an `Ipv6AddressInput` into an `Ipv6Address` (Effect `NetAddress.ipv6FromInput`).
pub fn ipv6_from_input(
  input : Ipv6AddressInput,
) -> Ipv6Address raise NetAddressError {
  match input {
    Address(v6) => v6
    Text(s) => Ipv6Address::parse(s[:])
    Segments(s0, s1, s2, s3, s4, s5, s6, s7) =>
      Ipv6Address::from_segments(s0, s1, s2, s3, s4, s5, s6, s7)
    RawBytes(bs) => Ipv6Address::from_bytes(bs[:])
  }
}

///|
/// Convert an `IpAddressInput` into an `IpAddress` (Effect `NetAddress.ipFromInput`).
pub fn ip_from_input(input : IpAddressInput) -> IpAddress raise NetAddressError {
  match input {
    Address(ip) => ip
    V4(v4_in) => V4(ipv4_from_input(v4_in))
    V6(v6_in) => V6(ipv6_from_input(v6_in))
    Text(s) => IpAddress::parse(s[:])
    RawBytes(bs) => IpAddress::from_bytes(bs[:])
  }
}

///|
/// Convert a trusted `IpAddressInput` into an `IpAddress`, aborting on invalid input
/// (Effect `NetAddress.ipFromInputUnsafe`).
pub fn ip_from_input_unsafe(input : IpAddressInput) -> IpAddress {
  ip_from_input(input) catch {
    err => abort(err.message())
  }
}

///|
/// Convert a `ScopedIpv6LiteralInput` into a zoned `Ipv6Address`
/// (Effect `NetAddress.scopedIpv6LiteralFromInput`). Rejects IPv6 addresses without a zone.
pub fn scoped_ipv6_literal_from_input(
  input : ScopedIpv6LiteralInput,
) -> Ipv6Address raise NetAddressError {
  match input {
    Address(v6) =>
      match v6.zone_id() {
        Some(_) => v6
        None =>
          raise net_err(
            v6.to_string(),
            "expected an IPv6 literal with a '%zone' suffix",
          )
      }
    Text(s) => scoped_ipv6_literal_from_string(s[:])
  }
}

///|
/// Convert an `InetAddressInput` into an `InetAddress`
/// (Effect `NetAddress.inetAddressFromInput`). Rejects nonzero `scope_id` on IPv4 addresses.
pub fn inet_address_from_input(
  input : InetAddressInput,
) -> InetAddress raise NetAddressError {
  match input {
    Address(inet) => inet
    Text(s) => InetAddress::parse(s[:])
    Parts(address~, port~, scope_id~) =>
      match ip_from_input(address) {
        V4(v4) =>
          match scope_id {
            Some(sid) if sid != 0U =>
              raise net_err(
                "\{v4}:\{port}",
                "scope_id requires an IPv6 address",
              )
            _ => V4(InetAddressV4::make(v4, port))
          }
        V6(v6) =>
          match scope_id {
            Some(sid) => V6(InetAddressV6::make(v6, port, scope_id=sid))
            None => InetAddress::make(V6(v6), port)
          }
      }
  }
}

///|
/// Convert a trusted `InetAddressInput` into an `InetAddress`, aborting on invalid input
/// (Effect `NetAddress.inetAddressFromInputUnsafe`).
pub fn inet_address_from_input_unsafe(input : InetAddressInput) -> InetAddress {
  inet_address_from_input(input) catch {
    err => abort(err.message())
  }
}

///|
/// Convert a `NetSocketAddressInput` into a `NetSocketAddress`
/// (Effect `NetAddress.socketAddressFromInput`).
pub fn socket_address_from_input(
  input : NetSocketAddressInput,
) -> NetSocketAddress raise NetAddressError {
  match input {
    Socket(sock) => sock
    Inet(inet_in) => Inet(inet_address_from_input(inet_in))
    UnixPath(path) => Unix(UnixPathAddress::make(path))
    Text(s) => NetSocketAddress::from_string(s[:])
  }
}

///|
/// Convert a trusted `NetSocketAddressInput` into a `NetSocketAddress`, aborting on invalid input
/// (Effect `NetAddress.socketAddressFromInputUnsafe`).
pub fn socket_address_from_input_unsafe(
  input : NetSocketAddressInput,
) -> NetSocketAddress {
  socket_address_from_input(input) catch {
    err => abort(err.message())
  }
}

///|
fn normalize_url_scheme(scheme : String) -> String raise NetAddressError {
  let len = scheme.length()
  if len == 0 {
    raise net_err(scheme, "URL scheme must not be empty")
  }
  let sb = StringBuilder()
  for i = 0; i < len; i = i + 1 {
    let cu = scheme.code_unit_at(i).to_int()
    let is_upper = cu >= 65 && cu <= 90
    let is_lower = cu >= 97 && cu <= 122
    let is_digit = cu >= 48 && cu <= 57
    if i == 0 {
      if !is_upper && !is_lower {
        raise net_err(scheme, "URL scheme must start with an ASCII letter")
      }
    } else if !is_upper &&
      !is_lower &&
      !is_digit &&
      cu != 43 &&
      cu != 45 &&
      cu != 46 {
      raise net_err(scheme, "invalid character in URL scheme")
    }
    let lowered = if is_upper { cu + 32 } else { cu }
    sb.write_char(lowered.unsafe_to_char())
  }
  sb.to_string()
}

///|
/// The host as the WHATWG URL serializer writes it: IPv6 in brackets as
/// compressed hexadecimal, with no dotted IPv4 tail (`[::ffff:102:304]`).
fn whatwg_url_host(ip : IpAddress) -> String {
  match ip {
    V4(v4) => v4.to_string()
    V6(v6) => {
      let segs = v6.to_segments()
      let mut best_start = -1
      let mut best_len = 0
      let mut run_start = -1
      for i = 0; i <= 8; i = i + 1 {
        if i < 8 && segs[i] == 0 {
          if run_start == -1 {
            run_start = i
          }
        } else if run_start != -1 {
          if i - run_start > best_len {
            best_start = run_start
            best_len = i - run_start
          }
          run_start = -1
        }
      }
      let buf = StringBuilder()
      buf.write_char('[')
      let mut i = 0
      while i < 8 {
        if best_len >= 2 && i == best_start {
          buf.write_string(if i == 0 { "::" } else { ":" })
          i = i + best_len
          continue
        }
        buf.write_string(format_hex_u16(segs[i]))
        if i < 7 {
          buf.write_char(':')
        }
        i = i + 1
      }
      buf.write_char(']')
      buf.to_string()
    }
  }
}

///|
/// Build a canonical URL string from an `IpAddress` or `InetAddress` and `scheme`
/// (default `"http"`, Effect `NetAddress.toUrl`). Rejects scoped IPv6 addresses
/// and invalid RFC 3986 schemes.
pub fn to_url(
  target : UrlTarget,
  scheme~ : String = "http",
) -> String raise NetAddressError {
  let norm_scheme = normalize_url_scheme(scheme)
  match target {
    Ip(V6(v6)) if v6.zone_id() is Some(_) =>
      raise net_err(
        v6.to_string(),
        "scoped IPv6 addresses are not supported by WHATWG URLs",
      )
    Ip(ip) => "\{norm_scheme}://\{whatwg_url_host(ip)}/"
    Inet(V6(i6)) if i6.scope_id != 0U =>
      raise net_err(
        i6.to_string(),
        "scoped IPv6 addresses are not supported by WHATWG URLs",
      )
    Inet(inet) => {
      let omit_port = (norm_scheme == "http" && inet.port() == 80) ||
        (norm_scheme == "https" && inet.port() == 443) ||
        (norm_scheme == "ws" && inet.port() == 80) ||
        (norm_scheme == "wss" && inet.port() == 443)
      if omit_port {
        "\{norm_scheme}://\{whatwg_url_host(inet.address())}/"
      } else {
        "\{norm_scheme}://\{whatwg_url_host(inet.address())}:\{inet.port()}/"
      }
    }
  }
}

///|
/// Format an IPv6 multicast interface index for a native multicast API.
pub fn format_multicast_interface(
  scope_id : UInt32,
  scope_ids : Map[String, UInt32],
  platform? : String,
) -> String {
  if scope_id == 0U {
    return "::"
  }
  let is_win32 = match platform {
    Some(p) => p == "win32"
    None => false
  }
  if !is_win32 {
    for entry in scope_ids {
      let (name, sid) = entry
      if sid == scope_id {
        return "::%\{name}"
      }
    }
  }
  "::%\{scope_id}"
}
