/// - **Overlay**: builder-values — Pure-MoonBit tri-target DomainName (RFC 1123 over the shared UTS #46 / NFC processing of `@Data.idna_to_ascii`), Host, HostPort, and hosts file parser.

// =============================================================================
// RFC 1123 domain validation over the shared UTS #46 processing (@Data.idna_to_ascii)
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
fn is_valid_ascii_label_char(cp : Int32) -> Bool {
  is_ascii_letter(cp) || is_ascii_digit(cp) || cp == 45 || cp == 95
}

///|
fn is_numeric_or_hex_label(label : StringView) -> Bool {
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
/// Longest input considered: a valid name has at most 253 ASCII characters,
/// and every code point of a Unicode label yields at least one of them, so
/// anything longer is rejected before the (quadratic) Punycode encoder runs.
const MAX_DOMAIN_INPUT_LENGTH = 1024

///|
/// True when `input` needs UTS #46 processing: it holds a non-ASCII code
/// point or a label starting with "xn--" (in any case) that must be verified.
fn needs_idna(input : StringView) -> Bool {
  let len = input.length()
  for i = 0; i < len; i = i + 1 {
    let c = input.code_unit_at(i).to_int()
    if c >= 0x80 {
      return true
    }
    if (i == 0 || input.code_unit_at(i - 1) == 46) &&
      i + 4 <= len &&
      (c == 120 || c == 88) &&
      (input.code_unit_at(i + 1) == 110 || input.code_unit_at(i + 1) == 78) &&
      input.code_unit_at(i + 2) == 45 &&
      input.code_unit_at(i + 3) == 45 {
      return true
    }
  }
  false
}

///|
fn is_domain_input_char(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  (c >= '0' && c <= '9') ||
  c == '_' ||
  c == '.' ||
  c == '-'
}

///|
/// Normalize a DNS name: UTS #46 ToASCII (`@Data.idna_to_ascii`, the same
/// mapping, NFC, label validity, CONTEXTJ and xn-- verification as Http Url
/// hosts, with CheckBidi on) for names that hold non-ASCII code points or
/// `xn--` labels, ASCII lower-casing otherwise; then RFC 1123 host rules
/// (letters, digits, hyphens and service-label underscores; 1..63 octets per
/// label, no leading or trailing hyphen, at most 253 octets, a non-numeric
/// last label), plus UTS #46 CheckHyphens on the Unicode form of A-labels.
fn normalize_domain_name(input : StringView) -> String raise NetAddressError {
  if input.length() > MAX_DOMAIN_INPUT_LENGTH {
    raise net_err(
      input.to_owned(),
      "domain name must be at most 253 characters",
    )
  }
  // Effect accepts only [A-Za-z0-9_.-] around non-ASCII code points before
  // URL host parsing; anything else is "invalid domain name".
  if input.iter().any(c => c.to_int() < 0x80 && !is_domain_input_char(c)) {
    raise net_err(input.to_owned(), "invalid domain name")
  }
  let ascii = if needs_idna(input) {
    match @Data.idna_to_ascii(input, check_bidi=true) {
      Some(a) => a
      None =>
        raise net_err(
          input.to_owned(),
          if input.iter().all(c => c.to_int() < 0x80) {
            "invalid pre-encoded Punycode (xn--) domain label"
          } else {
            "invalid internationalized domain name label"
          },
        )
    }
  } else {
    input.to_lower().to_owned()
  }
  if ascii == "." {
    return "."
  }
  let has_trailing_dot = ascii.has_suffix(".")
  let rel = if has_trailing_dot {
    ascii[0:ascii.length() - 1]
  } else {
    ascii[:]
  }
  if rel.length() == 0 {
    raise net_err(input.to_owned(), "domain name must not be empty")
  }
  if rel.length() > 253 {
    raise net_err(
      input.to_owned(),
      "domain name must be at most 253 characters",
    )
  }
  let labels = rel.split(".").to_array()
  for label in labels {
    if label.length() == 0 {
      raise net_err(input.to_owned(), "domain name labels must not be empty")
    }
    if label.length() > 63 {
      raise net_err(
        input.to_owned(),
        "domain name labels must be at most 63 characters",
      )
    }
    // UTS #46 CheckHyphens for the Unicode form of an A-label (ASCII labels
    // keep "--" in positions 3-4, as in "r3---sn-abc").
    let unicode = if label.has_prefix("xn--") {
      @Data.punycode_decode(label[4:].to_owned()).unwrap_or(label.to_owned())
    } else {
      label.to_owned()
    }
    if !label.iter().all(c => is_valid_ascii_label_char(c.to_int())) ||
      label.code_unit_at(0) == 45 ||
      label.code_unit_at(label.length() - 1) == 45 ||
      unicode.has_prefix("-") ||
      unicode.has_suffix("-") {
      raise net_err(
        input.to_owned(),
        "domain name labels must contain only letters, digits, hyphens, or underscores and must not start or end with a hyphen",
      )
    }
    if unicode.length() >= 4 &&
      unicode.code_unit_at(2) == 45 &&
      unicode.code_unit_at(3) == 45 &&
      label.has_prefix("xn--") {
      raise net_err(
        input.to_owned(),
        "invalid internationalized domain name label",
      )
    }
  }
  if is_numeric_or_hex_label(labels[labels.length() - 1]) {
    raise net_err(
      input.to_owned(),
      "the last domain name label must not be numeric",
    )
  }
  ascii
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
  let port = unpadded_port_text(input, port_text)
  if port > 65535 {
    raise net_err(
      input.to_owned(),
      "port must be an integer from 0 through 65535",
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
