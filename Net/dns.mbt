/// - **Overlay**: raii-async — Pure-MoonBit tri-target DNS record algebra, reverse PTR naming, NameServer parsing, and DnsResolver service + static Layer.

///|
/// Supported DNS resource record types.
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) enum DnsRecordType {
  /// IPv4 host address record.
  A
  /// IPv6 host address record.
  AAAA
  /// Canonical name alias record.
  CNAME
  /// Mail exchange record.
  MX
  /// Text record.
  TXT
  /// Service locator record.
  SRV
  /// Authoritative name server record.
  NS
  /// Reverse pointer record.
  PTR
  /// Start of authority record.
  SOA
  /// Certification authority authorization record.
  CAA
  /// Naming authority pointer record.
  NAPTR
  /// TLS certificate association record (DANE).
  TLSA
}

///|
/// Return all supported DNS record types, in Effect's `Dns.recordTypes` order.
pub fn DnsRecordType::all() -> Array[DnsRecordType] {
  [A, AAAA, CAA, CNAME, MX, NAPTR, NS, PTR, SOA, SRV, TLSA, TXT]
}

///|
/// Parse a DNS record type name (case-insensitive).
pub fn DnsRecordType::from_string(s : StringView) -> DnsRecordType? {
  match s.to_owned().to_upper() {
    "A" => Some(A)
    "AAAA" => Some(AAAA)
    "CNAME" => Some(CNAME)
    "MX" => Some(MX)
    "TXT" => Some(TXT)
    "SRV" => Some(SRV)
    "NS" => Some(NS)
    "PTR" => Some(PTR)
    "SOA" => Some(SOA)
    "CAA" => Some(CAA)
    "NAPTR" => Some(NAPTR)
    "TLSA" => Some(TLSA)
    _ => None
  }
}

///|
/// Format a DnsRecordType as its uppercase mnemonic (e.g. `"A"`, `"AAAA"`).
pub fn DnsRecordType::to_string(self : DnsRecordType) -> String {
  match self {
    A => "A"
    AAAA => "AAAA"
    CNAME => "CNAME"
    MX => "MX"
    TXT => "TXT"
    SRV => "SRV"
    NS => "NS"
    PTR => "PTR"
    SOA => "SOA"
    CAA => "CAA"
    NAPTR => "NAPTR"
    TLSA => "TLSA"
  }
}

///|
pub impl Show for DnsRecordType with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// A typed DNS resource record value.
#derive(Eq, @debug.Debug)
pub(all) enum DnsRecord {
  /// IPv4 address record.
  A(Ipv4Address)
  /// IPv6 address record.
  AAAA(Ipv6Address)
  /// Canonical name alias record.
  CNAME(target~ : DomainName)
  /// Mail exchange record with 16-bit preference and target host.
  MX(priority~ : Int32, exchange~ : DomainName)
  /// Text record consisting of one or more character-string chunks.
  TXT(chunks~ : Array[String])
  /// Service locator record (priority, weight, port, target).
  SRV(priority~ : Int32, weight~ : Int32, port~ : Int32, target~ : DomainName)
  /// Authoritative name server record.
  NS(host~ : DomainName)
  /// Reverse pointer record (may hold DNS-SD service names containing spaces).
  PTR(host~ : String)
  /// Start of authority record. `admin` is the responsible mailbox in DNS
  /// presentation text (it may hold `\.` escapes), as in Effect.
  SOA(
    primary~ : DomainName,
    admin~ : String,
    serial~ : UInt32,
    refresh~ : @Concurrent.Duration,
    retry~ : @Concurrent.Duration,
    expire~ : @Concurrent.Duration,
    minimum~ : @Concurrent.Duration,
  )
  /// Certification authority authorization record.
  CAA(critical~ : Bool, tag~ : String, value~ : String)
  /// Naming authority pointer record (RFC 3403).
  NAPTR(
    order~ : Int32,
    preference~ : Int32,
    flags~ : String,
    service~ : String,
    regexp~ : String,
    replacement~ : DomainName,
  )
  /// TLS certificate association record (RFC 6698).
  TLSA(
    cert_usage~ : Int32,
    selector~ : Int32,
    matching_type~ : Int32,
    data~ : Bytes,
  )
}

///|
/// Return the DnsRecordType discriminant of this record.
pub fn DnsRecord::record_type(self : DnsRecord) -> DnsRecordType {
  match self {
    A(_) => A
    AAAA(_) => AAAA
    CNAME(_) => CNAME
    MX(_) => MX
    TXT(_) => TXT
    SRV(_) => SRV
    NS(_) => NS
    PTR(_) => PTR
    SOA(_) => SOA
    CAA(_) => CAA
    NAPTR(_) => NAPTR
    TLSA(_) => TLSA
  }
}

///|
fn write_decimal_escape(sb : StringBuilder, b : Int32) -> Unit {
  let d0 = b / 100
  let d1 = b / 10 % 10
  let d2 = b % 10
  sb.write_char('\\')
  sb.write_char((48 + d0).unsafe_to_char())
  sb.write_char((48 + d1).unsafe_to_char())
  sb.write_char((48 + d2).unsafe_to_char())
}

///|
fn quote_dns_txt(s : String) -> String {
  let sb = StringBuilder()
  sb.write_char('"')
  for byte in @utf8.encode(s[:]) {
    let b = byte.to_int()
    if b == 0x22 || b == 0x5C {
      sb.write_char('\\')
      sb.write_char(b.unsafe_to_char())
    } else if b < 0x20 || b > 0x7E {
      write_decimal_escape(sb, b)
    } else {
      sb.write_char(b.unsafe_to_char())
    }
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn format_dns_name(text : String) -> String {
  let bytes = @utf8.encode(text[:])
  let sb = StringBuilder()
  let mut i = 0
  while i < bytes.length() {
    let b = bytes[i].to_int()
    if b == 0x5C {
      if i + 1 < bytes.length() {
        let next = bytes[i + 1].to_int()
        if next == 0x2E || next == 0x5C {
          sb.write_char('\\')
          sb.write_char(next.unsafe_to_char())
          i = i + 2
          continue
        }
      }
      sb.write_string("\\\\")
    } else if b <= 0x20 || b > 0x7E {
      write_decimal_escape(sb, b)
    } else if b == 0x22 ||
      b == 0x24 ||
      b == 0x28 ||
      b == 0x29 ||
      b == 0x3B ||
      b == 0x40 {
      sb.write_char('\\')
      sb.write_char(b.unsafe_to_char())
    } else {
      sb.write_char(b.unsafe_to_char())
    }
    i = i + 1
  }
  sb.to_string()
}

///|
fn duration_to_seconds(d : @Concurrent.Duration) -> Int64 {
  match d.to_millis() {
    Some(ms) => ms / 1000L
    None => 0L
  }
}

///|
/// SOA timers are 32-bit unsigned counts of whole seconds on the wire.
fn is_valid_soa_timer(d : @Concurrent.Duration) -> Bool {
  match d.to_nanos() {
    Some(ns) =>
      ns >= 0L &&
      ns % 1_000_000_000L == 0L &&
      ns / 1_000_000_000L <= 0xFFFFFFFFL
    None => false
  }
}

///|
fn hex_upper(data : Bytes) -> String {
  let digits = "0123456789ABCDEF"
  let sb = StringBuilder()
  for b in data {
    sb.write_char(digits[b.to_int() >> 4].unsafe_to_char())
    sb.write_char(digits[b.to_int() & 0xF].unsafe_to_char())
  }
  sb.to_string()
}

///|
/// Format this DNS record in presentation format prefixed by its type.
pub fn DnsRecord::format(self : DnsRecord) -> String {
  match self {
    A(ip) => "A \{ip.to_string()}"
    AAAA(ip) => "AAAA \{ip.without_zone().to_string()}"
    CNAME(target~) => "CNAME \{target.to_string()}"
    MX(priority~, exchange~) => "MX \{priority} \{exchange.to_string()}"
    TXT(chunks~) => {
      let sb = StringBuilder()
      sb.write_string("TXT")
      for c in chunks {
        sb.write_char(' ')
        sb.write_string(quote_dns_txt(c))
      }
      sb.to_string()
    }
    SRV(priority~, weight~, port~, target~) =>
      "SRV \{priority} \{weight} \{port} \{target.to_string()}"
    NS(host~) => "NS \{host.to_string()}"
    PTR(host~) => "PTR \{format_dns_name(host)}"
    SOA(primary~, admin~, serial~, refresh~, retry~, expire~, minimum~) =>
      "SOA \{primary.to_string()} \{format_dns_name(admin)} \{serial} \{duration_to_seconds(refresh)} \{duration_to_seconds(retry)} \{duration_to_seconds(expire)} \{duration_to_seconds(minimum)}"
    CAA(critical~, tag~, value~) => {
      let flag = if critical { 128 } else { 0 }
      "CAA \{flag} \{tag} \{quote_dns_txt(value)}"
    }
    NAPTR(order~, preference~, flags~, service~, regexp~, replacement~) =>
      "NAPTR \{order} \{preference} \{quote_dns_txt(flags)} \{quote_dns_txt(service)} \{quote_dns_txt(regexp)} \{replacement.to_string()}"
    TLSA(cert_usage~, selector~, matching_type~, data~) =>
      "TLSA \{cert_usage} \{selector} \{matching_type} \{hex_upper(data)}"
  }
}

///|
/// Format this DNS record in presentation format.
pub fn DnsRecord::to_string(self : DnsRecord) -> String {
  self.format()
}

///|
pub impl Show for DnsRecord with fn output(self, logger) {
  logger.write_string(self.to_string())
}

// =============================================================================
// NameServer
// =============================================================================

///|
/// A DNS name server endpoint (defaults to UDP/TCP port 53).
#derive(Eq, Compare, Hash, @debug.Debug)
pub(all) struct NameServer {
  address : InetAddress
}

///|
/// Construct a NameServer from an IpAddress using port 53 (or custom port).
pub fn NameServer::from_ip(
  ip : IpAddress,
  port~ : Int32 = 53,
) -> NameServer raise NetAddressError {
  { address: InetAddress::make(ip, port), }
}

///|
/// Construct a NameServer from an InetAddress.
pub fn NameServer::from_inet(address : InetAddress) -> NameServer {
  { address, }
}

///|
/// Parse a name server address string: bare IP (defaults to port 53), `IPv4:port`, or `[IPv6]:port`.
pub fn NameServer::from_string(
  input : StringView,
) -> NameServer raise NetAddressError {
  // Effect: input.startsWith("[") || /^[^:]*:\d+$/.test(input) ? input
  //   : input.includes(":") ? "[input]:53" : "input:53"
  let first_colon = index_of_char(input, 58, 0)
  let host_port = first_colon >= 0 &&
    first_colon == last_index_of_char(input, 58) &&
    is_ascii_digits(input[first_colon + 1:])
  let text = if (input.length() > 0 && input.code_unit_at(0) == 91) || host_port {
    input.to_owned()
  } else if first_colon >= 0 {
    "[\{input}]:53"
  } else {
    "\{input}:53"
  }
  { address: InetAddress::parse(text), }
}

///|
/// Format as `IPv4:port` or `[IPv6]:port`.
pub fn NameServer::to_string(self : NameServer) -> String {
  self.address.to_string()
}

///|
pub impl Show for NameServer with fn output(self, logger) {
  logger.write_string(self.to_string())
}

// =============================================================================
// Top-level Effect Dns helpers
// =============================================================================

///|
/// Return all supported DNS record types.
pub fn record_types() -> Array[DnsRecordType] {
  DnsRecordType::all()
}

///|
fn is_uint16(n : Int32) -> Bool {
  n >= 0 && n <= 0xFFFF
}

///|
fn is_uint8(n : Int32) -> Bool {
  n >= 0 && n <= 0xFF
}

///|
fn invalid_record(record : DnsRecord, field : String) -> NetAddressError {
  let t = record.record_type().to_string()
  net_err(record.format(), "invalid \{t} record \{field}")
}

///|
/// Validate a DnsRecord as Effect's `Dns.makeRecord` does, checking the fields in
/// Effect's order and failing with `invalid <TYPE> record <field>` (uint16 /
/// uint8 ranges, a non-empty CAA tag of ASCII letters and digits, non-empty TXT
/// chunks, PTR host and SOA admin, whole-second 32-bit SOA timers, non-empty TLSA
/// data). An AAAA address must not carry an IPv6 zone.
pub fn make_record(record : DnsRecord) -> DnsRecord raise NetAddressError {
  match record {
    A(_) | CNAME(_) | NS(_) => ()
    AAAA(v6) =>
      if v6.zone_id() is Some(_) {
        raise invalid_record(record, "address")
      }
    CAA(tag~, ..) => {
      let mut ok = tag.length() > 0
      for i = 0; i < tag.length(); i = i + 1 {
        let ch = tag.code_unit_at(i).to_int()
        if !is_ascii_letter(ch) && !is_ascii_digit(ch) {
          ok = false
        }
      }
      if !ok {
        raise invalid_record(record, "tag")
      }
    }
    MX(priority~, ..) =>
      if !is_uint16(priority) {
        raise invalid_record(record, "priority")
      }
    NAPTR(order~, preference~, ..) =>
      if !is_uint16(order) {
        raise invalid_record(record, "order")
      } else if !is_uint16(preference) {
        raise invalid_record(record, "preference")
      }
    PTR(host~) => if host.length() == 0 { raise invalid_record(record, "host") }
    SOA(admin~, refresh~, retry~, expire~, minimum~, ..) =>
      if admin.length() == 0 {
        raise invalid_record(record, "admin")
      } else if !is_valid_soa_timer(refresh) {
        raise invalid_record(record, "refresh")
      } else if !is_valid_soa_timer(retry) {
        raise invalid_record(record, "retry")
      } else if !is_valid_soa_timer(expire) {
        raise invalid_record(record, "expire")
      } else if !is_valid_soa_timer(minimum) {
        raise invalid_record(record, "minimum")
      }
    SRV(priority~, weight~, port~, ..) =>
      if !is_uint16(port) {
        raise invalid_record(record, "port")
      } else if !is_uint16(priority) {
        raise invalid_record(record, "priority")
      } else if !is_uint16(weight) {
        raise invalid_record(record, "weight")
      }
    TLSA(cert_usage~, selector~, matching_type~, data~) =>
      if !is_uint8(cert_usage) {
        raise invalid_record(record, "certUsage")
      } else if !is_uint8(selector) {
        raise invalid_record(record, "selector")
      } else if !is_uint8(matching_type) {
        raise invalid_record(record, "matchingType")
      } else if data.length() == 0 {
        raise invalid_record(record, "data")
      }
    TXT(chunks~) =>
      if chunks.length() == 0 {
        raise invalid_record(record, "chunks")
      }
  }
  record
}

///|
/// Format a DnsRecord in DNS presentation format prefixed by its type.
pub fn format_record(record : DnsRecord) -> String {
  record.format()
}

///|
/// Build the reverse-lookup domain name for an IpAddress (`in-addr.arpa` for IPv4, `ip6.arpa` for IPv6).
pub fn reverse_name(address : IpAddress) -> DomainName {
  match address {
    V4(v4) => {
      let (a, b, c, d) = v4.octets()
      {
        name: "\{d.to_int()}.\{c.to_int()}.\{b.to_int()}.\{a.to_int()}.in-addr.arpa",
      }
    }
    V6(v6) => {
      let bytes = v6.to_bytes()
      let sb = StringBuilder()
      let mut i = 15
      while i >= 0 {
        let oct = bytes[i].to_int()
        sb.write_char(hex_char(oct & 0xf))
        sb.write_char('.')
        sb.write_char(hex_char((oct >> 4) & 0xf))
        sb.write_char('.')
        i = i - 1
      }
      sb.write_string("ip6.arpa")
      { name: sb.to_string(), }
    }
  }
}

///|
/// Flexible input accepted by `name_server_from_input`
/// (Effect `Dns.nameServerFromInput`): a `NameServer`, a string (parsed via
/// `NameServer::from_string`), an `InetAddressInput` (preserving its port),
/// or an `IpAddressInput` (defaulting to port 53).
#derive(Eq, @debug.Debug)
pub(all) enum NameServerInput {
  Server(NameServer)
  Text(String)
  Inet(InetAddressInput)
  Ip(IpAddressInput)
}

///|
/// Convert a `NameServerInput` into a `NameServer` (Effect `Dns.nameServerFromInput`).
pub fn name_server_from_input(
  input : NameServerInput,
) -> NameServer raise NetAddressError {
  match input {
    Server(ns) => ns
    Text(s) => NameServer::from_string(s[:])
    Inet(inet_in) => NameServer::from_inet(inet_address_from_input(inet_in))
    Ip(ip_in) => NameServer::from_ip(ip_from_input(ip_in), port=53)
  }
}

///|
/// Parse a name server address string into a NameServer (port defaults to 53).
pub fn name_server_from_string(
  input : StringView,
) -> NameServer raise NetAddressError {
  NameServer::from_string(input)
}

// =============================================================================
// DnsError & DnsResolver Service
// =============================================================================

///|
/// Normalized reason for a failed DNS lookup, query, or reverse lookup.
#derive(Eq, @debug.Debug)
pub(all) enum DnsErrorReason {
  /// No matching records were found for the name/type/family.
  NotFound
  /// Query timed out.
  Timeout
  /// Transient server or network failure.
  Temporary
  /// Query was refused by the server.
  Refused
  /// Server returned SERVFAIL.
  ServerFailure
  /// Server reported a format error in the query (FORMERR).
  FormatError
  /// The supplied hostname or IP was malformed.
  BadName
  /// Platform returned unparseable or invalid DNS records.
  InvalidResponse
  /// Operation or record type is unsupported on this platform/resolver.
  Unsupported
  /// Unclassified error.
  Unknown
}

///|
/// Format a DnsErrorReason name.
pub fn DnsErrorReason::to_string(self : DnsErrorReason) -> String {
  match self {
    NotFound => "NotFound"
    Timeout => "Timeout"
    Temporary => "Temporary"
    Refused => "Refused"
    ServerFailure => "ServerFailure"
    FormatError => "FormatError"
    BadName => "BadName"
    InvalidResponse => "InvalidResponse"
    Unsupported => "Unsupported"
    Unknown => "Unknown"
  }
}

///|
pub impl Show for DnsErrorReason with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// Failure returned by a DnsResolver operation.
#derive(Eq, @debug.Debug)
pub(all) suberror DnsError {
  /// Structured DNS failure carrying reason, method name, target name, optional record type, and detail.
  DnsError(
    reason~ : DnsErrorReason,
    method_name~ : String,
    hostname~ : String,
    record_type~ : DnsRecordType?,
    detail~ : String,
  )
}

///|
/// Effect's `DnsError` message: `<reason>: Dns.<method> (<hostname>[ <type>])`.
/// The detail (Effect's `cause`) is not part of it; `Show` appends it.
pub fn DnsError::message(self : DnsError) -> String {
  match self {
    DnsError(reason~, method_name~, hostname~, record_type~, ..) => {
      let rt = match record_type {
        Some(t) => " \{t.to_string()}"
        None => ""
      }
      "\{reason.to_string()}: Dns.\{method_name} (\{hostname}\{rt})"
    }
  }
}

///|
/// True when the DNS failure is transient (`Timeout`, `Temporary`, or `ServerFailure`).
pub fn DnsError::is_temporary(self : DnsError) -> Bool {
  match self {
    DnsError(reason~, ..) =>
      reason == Timeout || reason == Temporary || reason == ServerFailure
  }
}

///|
pub impl Show for DnsError with fn output(self, logger) {
  logger.write_string(self.message())
  if self is DnsError(detail~, ..) && detail.length() > 0 {
    logger.write_string(": ")
    logger.write_string(detail)
  }
}

///|
fn dns_error(
  reason : DnsErrorReason,
  method_name : String,
  hostname : String,
  record_type? : DnsRecordType,
  detail~ : String = "",
) -> DnsError {
  DnsError(reason~, method_name~, hostname~, record_type~, detail~)
}

///|
/// Service that resolves domain names to IP addresses, queries DNS resource records,
/// and performs reverse PTR lookups (Effect Dns).
pub struct DnsResolver {
  priv lookup_fn : async (DomainName, IpFamily?) -> @Concurrent.Outcome[
    Array[IpAddress],
    DnsError,
  ] noraise
  priv resolve_fn : async (DomainName, DnsRecordType) -> @Concurrent.Outcome[
    Array[DnsRecord],
    DnsError,
  ] noraise
  priv reverse_fn : async (IpAddress) -> @Concurrent.Outcome[
    Array[DomainName],
    DnsError,
  ] noraise
}

///|
/// Construct a DnsResolver service from custom lookup, optional record resolve, and optional reverse callbacks.
/// Inputs are validated and normalized, duplicates are removed, and empty results become `NotFound`.
pub fn DnsResolver::make(
  lookup~ : async (DomainName, IpFamily?) -> @Concurrent.Outcome[
    Array[IpAddress],
    DnsError,
  ] noraise,
  resolve? : async (DomainName, DnsRecordType) -> @Concurrent.Outcome[
    Array[DnsRecord],
    DnsError,
  ] noraise,
  reverse? : async (IpAddress) -> @Concurrent.Outcome[Array[String], DnsError] noraise,
) -> DnsResolver {
  let resolve_impl : async (DomainName, DnsRecordType) -> @Concurrent.Outcome[
    Array[DnsRecord],
    DnsError,
  ] noraise = match resolve {
    Some(f) => f
    None =>
      (name, rtype) => {
        Failure(
          dns_error(Unsupported, "resolve", name.to_string(), record_type=rtype),
        )
      }
  }
  let lookup_wrapped : async (DomainName, IpFamily?) -> @Concurrent.Outcome[
    Array[IpAddress],
    DnsError,
  ] noraise = (host, family) => {
    match lookup(host, family) {
      Success(addrs) => {
        let filtered : Array[IpAddress] = []
        for a in addrs {
          let ok_fam = match family {
            Some(f) => a.family() == f
            None => true
          }
          if ok_fam && !filtered.contains(a) {
            filtered.push(a)
          }
        }
        if filtered.length() == 0 {
          Failure(dns_error(NotFound, "lookup", host.to_string()))
        } else {
          Success(filtered)
        }
      }
      other => other
    }
  }
  let resolve_wrapped : async (DomainName, DnsRecordType) -> @Concurrent.Outcome[
    Array[DnsRecord],
    DnsError,
  ] noraise = (name, rtype) => {
    match resolve_impl(name, rtype) {
      Success(recs) => {
        let filtered : Array[DnsRecord] = []
        for r in recs {
          if r.record_type() == rtype && !filtered.contains(r) {
            filtered.push(r)
          }
        }
        if filtered.length() == 0 {
          Failure(
            dns_error(NotFound, "resolve", name.to_string(), record_type=rtype),
          )
        } else {
          Success(filtered)
        }
      }
      other => other
    }
  }
  let reverse_wrapped : async (IpAddress) -> @Concurrent.Outcome[
    Array[DomainName],
    DnsError,
  ] noraise = addr => {
    let raw_names : @Concurrent.Outcome[Array[String], DnsError] = match
      reverse {
      Some(f) => f(addr)
      None =>
        match resolve_impl(reverse_name(addr), PTR) {
          Success(recs) => {
            let names : Array[String] = []
            for r in recs {
              match r {
                PTR(host~) => names.push(host)
                _ => ()
              }
            }
            Success(names)
          }
          Failure(DnsError(reason~, detail~, ..)) =>
            Failure(dns_error(reason, "reverse", addr.to_string(), detail~))
          FailureWithCleanup(DnsError(reason~, detail~, ..), c) =>
            FailureWithCleanup(
              dns_error(reason, "reverse", addr.to_string(), detail~),
              c,
            )
          Interrupted(r) => Interrupted(r)
          InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
          Defect(d) => Defect(d)
        }
    }
    match raw_names {
      Success(names) => {
        let valid : Array[DomainName] = []
        for n in names {
          let mut ascii_only = true
          for ch in n {
            if ch.to_int() >= 128 {
              ascii_only = false
              break
            }
          }
          if ascii_only {
            let parsed : DomainName? = try
              Some(DomainName::from_string(n[:]))
            catch {
              _ => None
            } noraise {
              v => v
            }
            if parsed is Some(d) && !valid.contains(d) {
              valid.push(d)
            }
          }
        }
        if valid.length() > 0 {
          Success(valid)
        } else if names.length() > 0 {
          Failure(dns_error(InvalidResponse, "reverse", addr.to_string()))
        } else {
          Failure(dns_error(NotFound, "reverse", addr.to_string()))
        }
      }
      Failure(e) => Failure(e)
      FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      Defect(d) => Defect(d)
    }
  }
  {
    lookup_fn: lookup_wrapped,
    resolve_fn: resolve_wrapped,
    reverse_fn: reverse_wrapped,
  }
}

///|
priv struct StaticZoneEntry {
  addresses : Array[IpAddress]
  records : Array[DnsRecord]
}

///|
/// Create a static in-memory DnsResolver answering from fixed hosts and DNS records.
/// `hosts` entries answer `lookup` and `reverse`; `records` entries answer `lookup` (`A`/`AAAA`), `resolve`, and `reverse` (`PTR`).
pub fn DnsResolver::make_static(
  hosts~ : ArrayView[(String, ArrayView[String])] = [],
  records~ : ArrayView[(String, ArrayView[DnsRecord])] = [],
) -> DnsResolver raise NetAddressError {
  let entries : Map[String, StaticZoneEntry] = Map([])
  fn get_or_init(name : String) -> StaticZoneEntry raise NetAddressError {
    let dom = DomainName::from_string(name[:])
    let key = dom.to_relative().as_string()
    match entries.get(key) {
      Some(entry) => entry
      None => {
        let entry : StaticZoneEntry = { addresses: [], records: [], }
        entries[key] = entry
        entry
      }
    }
  }
  for host_pair in hosts {
    let (name, ip_strs) = host_pair
    let entry = get_or_init(name)
    for ip_str in ip_strs {
      entry.addresses.push(IpAddress::parse(ip_str[:]))
    }
  }
  for rec_pair in records {
    let (name, recs) = rec_pair
    let entry = get_or_init(name)
    for r in recs {
      entry.records.push(make_record(r))
    }
  }
  let lookup_fn : async (DomainName, IpFamily?) -> @Concurrent.Outcome[
    Array[IpAddress],
    DnsError,
  ] noraise = (host, _family) => {
    let key = host.to_relative().as_string()
    let out : Array[IpAddress] = []
    match entries.get(key) {
      Some(e) => {
        for a in e.addresses {
          out.push(a)
        }
        for r in e.records {
          match r {
            A(v4) => out.push(V4(v4))
            AAAA(v6) => out.push(V6(v6))
            _ => ()
          }
        }
      }
      None => ()
    }
    Success(out)
  }
  let resolve_fn : async (DomainName, DnsRecordType) -> @Concurrent.Outcome[
    Array[DnsRecord],
    DnsError,
  ] noraise = (name, _rtype) => {
    let key = name.to_relative().as_string()
    match entries.get(key) {
      Some(e) => Success(e.records.copy())
      None => Success([])
    }
  }
  let reverse_fn : async (IpAddress) -> @Concurrent.Outcome[
    Array[String],
    DnsError,
  ] noraise = addr => {
    let out : Array[String] = []
    for kv in entries {
      let (name, entry) = kv
      if entry.addresses.contains(addr) {
        out.push(name)
      }
    }
    let ptr_key = reverse_name(addr).to_relative().as_string()
    match entries.get(ptr_key) {
      Some(e) =>
        for r in e.records {
          match r {
            PTR(host~) => out.push(host)
            _ => ()
          }
        }
      None => ()
    }
    Success(out)
  }
  DnsResolver::make(lookup=lookup_fn, resolve=resolve_fn, reverse=reverse_fn)
}

///|
/// Look up IP addresses for a domain name (optionally filtered by `family`).
pub async fn DnsResolver::lookup(
  self : DnsResolver,
  host : StringView,
  family? : IpFamily,
) -> @Concurrent.Outcome[Array[IpAddress], DnsError] noraise {
  let dom = DomainName::from_string(host) catch {
    e =>
      return Failure(
        dns_error(BadName, "lookup", host.to_owned(), detail=e.message()),
      )
  }
  (self.lookup_fn)(dom, family)
}

///|
/// Query DNS resource records of `record_type` for `name`.
pub async fn DnsResolver::resolve(
  self : DnsResolver,
  name : StringView,
  record_type : DnsRecordType,
) -> @Concurrent.Outcome[Array[DnsRecord], DnsError] noraise {
  let dom = DomainName::from_string(name) catch {
    e =>
      return Failure(
        dns_error(
          BadName,
          "resolve",
          name.to_owned(),
          record_type~,
          detail=e.message(),
        ),
      )
  }
  (self.resolve_fn)(dom, record_type)
}

///|
/// Query IPv4 `A` records for `name`.
pub async fn DnsResolver::resolve_a(
  self : DnsResolver,
  name : StringView,
) -> @Concurrent.Outcome[Array[Ipv4Address], DnsError] noraise {
  match self.resolve(name, A) {
    Success(recs) => {
      let out : Array[Ipv4Address] = []
      for r in recs {
        match r {
          A(v4) => out.push(v4)
          _ => ()
        }
      }
      if out.length() == 0 {
        Failure(dns_error(NotFound, "resolve", name.to_owned(), record_type=A))
      } else {
        Success(out)
      }
    }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Query IPv6 `AAAA` records for `name`.
pub async fn DnsResolver::resolve_aaaa(
  self : DnsResolver,
  name : StringView,
) -> @Concurrent.Outcome[Array[Ipv6Address], DnsError] noraise {
  match self.resolve(name, AAAA) {
    Success(recs) => {
      let out : Array[Ipv6Address] = []
      for r in recs {
        match r {
          AAAA(v6) => out.push(v6)
          _ => ()
        }
      }
      if out.length() == 0 {
        Failure(
          dns_error(NotFound, "resolve", name.to_owned(), record_type=AAAA),
        )
      } else {
        Success(out)
      }
    }
    Failure(e) => Failure(e)
    FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Perform a reverse PTR lookup for an IpAddress.
pub async fn DnsResolver::reverse(
  self : DnsResolver,
  address : IpAddress,
) -> @Concurrent.Outcome[Array[DomainName], DnsError] noraise {
  (self.reverse_fn)(address)
}

///|
let dns_resolver_tag : @Layer.ServiceTag[DnsResolver] = @Layer.ServiceTag::new(
  "opraying/concurrent/Net/DnsResolver",
)

///|
/// Service tag under which a DnsResolver is registered in a @Layer.Context.
pub fn DnsResolver::tag() -> @Layer.ServiceTag[DnsResolver] {
  dns_resolver_tag
}

///|
/// Layer that provides an existing DnsResolver under DnsResolver::tag().
pub fn[E] DnsResolver::layer(resolver : DnsResolver) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(dns_resolver_tag, resolver)
}

///|
/// Layer that constructs and provides a static in-memory DnsResolver.
pub fn DnsResolver::layer_static(
  hosts~ : ArrayView[(String, ArrayView[String])] = [],
  records~ : ArrayView[(String, ArrayView[DnsRecord])] = [],
) -> @Layer.Layer[NetAddressError] {
  try DnsResolver::make_static(hosts~, records~) catch {
    err => @Layer.Layer::fail(err)
  } noraise {
    resolver => @Layer.Layer::succeed(dns_resolver_tag, resolver)
  }
}
