/// - **Overlay**: raii-async — Pure-MoonBit RFC 1035 DNS wire codec (with cycle-safe name decompression) and live UDP DnsResolver::udp.

///|
/// A single question entry in an RFC 1035 DNS message.
#derive(Eq, @debug.Debug)
pub(all) struct DnsQuestion {
  name : String
  record_type : DnsRecordType
}

///|
/// Write a human-readable representation of this DnsQuestion to `logger`.
pub fn DnsQuestion::output(self : DnsQuestion, logger : &Logger) -> Unit {
  logger.write_string(
    "DnsQuestion(\{self.name} \{self.record_type.to_string()})",
  )
}

///|
pub impl Show for DnsQuestion with fn output(self, logger) {
  self.output(logger)
}

///|
/// A decoded or constructible RFC 1035 DNS wire message.
#derive(Eq, @debug.Debug)
pub(all) struct DnsMessage {
  id : UInt16
  is_response : Bool
  rcode : Int32
  recursion_desired : Bool
  recursion_available : Bool
  questions : Array[DnsQuestion]
  answers : Array[DnsRecord]
}

///|
/// Write a human-readable representation of this DnsMessage to `logger`.
pub fn DnsMessage::output(self : DnsMessage, logger : &Logger) -> Unit {
  let kind = if self.is_response { "response" } else { "query" }
  logger.write_string(
    "DnsMessage(id=\{self.id}, \{kind}, rcode=\{self.rcode}, q=\{self.questions.length()}, a=\{self.answers.length()})",
  )
}

///|
pub impl Show for DnsMessage with fn output(self, logger) {
  self.output(logger)
}

///|
const DNS_CLASS_IN : UInt16 = 1

///|
const DNS_MAX_POINTER_HOPS : Int32 = 64

///|
fn dns_record_type_to_u16(rt : DnsRecordType) -> UInt16 {
  match rt {
    A => 1
    NS => 2
    CNAME => 5
    SOA => 6
    PTR => 12
    MX => 15
    TXT => 16
    AAAA => 28
    SRV => 33
    NAPTR => 35
    TLSA => 52
    CAA => 257
  }
}

///|
fn dns_record_type_from_u16(code : UInt16) -> DnsRecordType? {
  match code.to_int() {
    1 => Some(A)
    2 => Some(NS)
    5 => Some(CNAME)
    6 => Some(SOA)
    12 => Some(PTR)
    15 => Some(MX)
    16 => Some(TXT)
    28 => Some(AAAA)
    33 => Some(SRV)
    35 => Some(NAPTR)
    52 => Some(TLSA)
    257 => Some(CAA)
    _ => None
  }
}

///|
fn dns_push_u16(buf : Array[Byte], v : UInt16) -> Unit {
  let n = v.to_int()
  buf.push(((n >> 8) & 0xFF).to_byte())
  buf.push((n & 0xFF).to_byte())
}

///|
fn dns_push_u32(buf : Array[Byte], v : UInt32) -> Unit {
  buf.push(((v >> 24) & 0xFFU).reinterpret_as_int().to_byte())
  buf.push(((v >> 16) & 0xFFU).reinterpret_as_int().to_byte())
  buf.push(((v >> 8) & 0xFFU).reinterpret_as_int().to_byte())
  buf.push((v & 0xFFU).reinterpret_as_int().to_byte())
}

///|
fn dns_read_u16(packet : BytesView, off : Int32) -> UInt16 raise DnsError {
  if off < 0 || off + 2 > packet.length() {
    raise dns_error(
      InvalidResponse,
      "decode",
      "",
      detail="truncated 16-bit field at offset \{off}",
    )
  }
  let hi = packet[off].to_int()
  let lo = packet[off + 1].to_int()
  ((hi << 8) | lo).to_uint16()
}

///|
fn dns_read_u32(packet : BytesView, off : Int32) -> UInt32 raise DnsError {
  if off < 0 || off + 4 > packet.length() {
    raise dns_error(
      InvalidResponse,
      "decode",
      "",
      detail="truncated 32-bit field at offset \{off}",
    )
  }
  let b0 = packet[off].to_int().reinterpret_as_uint()
  let b1 = packet[off + 1].to_int().reinterpret_as_uint()
  let b2 = packet[off + 2].to_int().reinterpret_as_uint()
  let b3 = packet[off + 3].to_int().reinterpret_as_uint()
  (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
}

///|
fn dns_encode_wire_name(
  buf : Array[Byte],
  name : StringView,
  method_name : String,
) -> Unit raise DnsError {
  if name.length() == 0 || name == "." {
    buf.push(b'\x00')
    return
  }
  let trimmed = if name.code_unit_at(name.length() - 1) == 46 {
    name[0:name.length() - 1]
  } else {
    name
  }
  if trimmed.length() == 0 {
    buf.push(b'\x00')
    return
  }
  let mut start = 0
  let mut wire_len = 0
  let len = trimmed.length()
  for i = 0; i <= len; i = i + 1 {
    if i == len || trimmed.code_unit_at(i) == 46 {
      let label = trimmed[start:i]
      let label_bytes = @utf8.encode(label)
      let llen = label_bytes.length()
      if llen == 0 || llen > 63 {
        raise dns_error(
          BadName,
          method_name,
          name.to_owned(),
          detail="DNS label length \{llen} out of range 1..63",
        )
      }
      wire_len = wire_len + 1 + llen
      if wire_len >= 255 {
        raise dns_error(
          BadName,
          method_name,
          name.to_owned(),
          detail="DNS wire name exceeds 255 bytes",
        )
      }
      buf.push(llen.to_byte())
      for b in label_bytes {
        buf.push(b)
      }
      start = i + 1
    }
  }
  buf.push(b'\x00')
}

///|
fn dns_decode_wire_name(
  packet : BytesView,
  start : Int32,
) -> (String, Int32) raise DnsError {
  let plen = packet.length()
  let mut cur = start
  let mut jumped = false
  let mut end_off = start
  let mut hops = 0
  let mut wire_len = 0
  let labels : Array[String] = []
  while true {
    if cur < 0 || cur >= plen {
      raise dns_error(
        InvalidResponse,
        "decode",
        "",
        detail="DNS name extends beyond packet bounds",
      )
    }
    let tag = packet[cur].to_int()
    if tag == 0 {
      if !jumped {
        end_off = cur + 1
      }
      break
    } else if (tag & 0xC0) == 0xC0 {
      if cur + 1 >= plen {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          detail="truncated DNS compression pointer",
        )
      }
      let ptr = ((tag & 0x3F) << 8) | packet[cur + 1].to_int()
      if ptr < 0 || ptr >= plen {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          detail="DNS compression pointer out of bounds: \{ptr}",
        )
      }
      if !jumped {
        end_off = cur + 2
        jumped = true
      }
      hops = hops + 1
      if hops > DNS_MAX_POINTER_HOPS {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          detail="DNS compression pointer hop limit (>64) exceeded",
        )
      }
      cur = ptr
    } else if (tag & 0xC0) != 0 {
      raise dns_error(
        InvalidResponse,
        "decode",
        "",
        detail="invalid DNS label header byte: \{tag}",
      )
    } else {
      if cur + 1 + tag > plen {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          detail="truncated DNS label of length \{tag}",
        )
      }
      wire_len = wire_len + 1 + tag
      if wire_len >= 255 {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          detail="decoded DNS name exceeds 255 wire bytes",
        )
      }
      let label_str = @utf8.decode(packet[cur + 1:cur + 1 + tag]) catch {
        _ =>
          raise dns_error(
            InvalidResponse,
            "decode",
            "",
            detail="invalid UTF-8 in DNS label",
          )
      }
      labels.push(label_str)
      cur = cur + 1 + tag
    }
  }
  if labels.length() == 0 {
    (".", end_off)
  } else {
    let sb = StringBuilder()
    for i = 0; i < labels.length(); i = i + 1 {
      if i > 0 {
        sb.write_char('.')
      }
      sb.write_string(labels[i])
    }
    (sb.to_string(), end_off)
  }
}

///|
fn dns_parse_domain(raw : String) -> DomainName raise DnsError {
  DomainName::from_string(raw[:]) catch {
    e =>
      raise dns_error(
        InvalidResponse,
        "decode",
        raw,
        detail="invalid domain name in DNS RDATA: \{e.message()}",
      )
  }
}

///|
fn dns_duration_u32_secs(
  d : @Concurrent.Duration,
  field : String,
) -> UInt32 raise DnsError {
  match d.to_millis() {
    Some(ms) => {
      let secs = ms / 1000L
      if secs < 0L || secs > 0xFFFFFFFFL {
        raise dns_error(
          InvalidResponse,
          "encode_response",
          "",
          detail="SOA \{field} out of 32-bit unsigned second range: \{secs}",
        )
      }
      secs.to_uint()
    }
    None =>
      raise dns_error(
        InvalidResponse,
        "encode_response",
        "",
        detail="SOA \{field} must be finite",
      )
  }
}

///|
fn dns_encode_rdata(record : DnsRecord) -> Array[Byte] raise DnsError {
  let out : Array[Byte] = []
  match record {
    A(v4) =>
      for b in v4.to_bytes() {
        out.push(b)
      }
    AAAA(v6) =>
      for b in v6.without_zone().to_bytes() {
        out.push(b)
      }
    CNAME(target~) =>
      dns_encode_wire_name(out, target.as_string()[:], "encode_response")
    NS(host~) =>
      dns_encode_wire_name(out, host.as_string()[:], "encode_response")
    PTR(host~) => dns_encode_wire_name(out, host[:], "encode_response")
    MX(priority~, exchange~) => {
      if priority < 0 || priority > 65535 {
        raise dns_error(
          InvalidResponse,
          "encode_response",
          "",
          detail="MX priority out of range: \{priority}",
        )
      }
      dns_push_u16(out, priority.to_uint16())
      dns_encode_wire_name(out, exchange.as_string()[:], "encode_response")
    }
    TXT(chunks~) => {
      if chunks.length() == 0 {
        raise dns_error(
          InvalidResponse,
          "encode_response",
          "",
          detail="TXT record must have at least one chunk",
        )
      }
      for chunk in chunks {
        let bytes = @utf8.encode(chunk[:])
        if bytes.length() > 255 {
          raise dns_error(
            InvalidResponse,
            "encode_response",
            "",
            detail="TXT chunk exceeds 255 bytes",
          )
        }
        out.push(bytes.length().to_byte())
        for b in bytes {
          out.push(b)
        }
      }
    }
    SRV(priority~, weight~, port~, target~) => {
      if priority < 0 ||
        priority > 65535 ||
        weight < 0 ||
        weight > 65535 ||
        port < 0 ||
        port > 65535 {
        raise dns_error(
          InvalidResponse,
          "encode_response",
          "",
          detail="SRV numeric fields must be in 0..65535",
        )
      }
      dns_push_u16(out, priority.to_uint16())
      dns_push_u16(out, weight.to_uint16())
      dns_push_u16(out, port.to_uint16())
      dns_encode_wire_name(out, target.as_string()[:], "encode_response")
    }
    SOA(primary~, admin~, serial~, refresh~, retry~, expire~, minimum~) => {
      dns_encode_wire_name(out, primary.as_string()[:], "encode_response")
      dns_encode_wire_name(out, admin[:], "encode_response")
      dns_push_u32(out, serial)
      dns_push_u32(out, dns_duration_u32_secs(refresh, "refresh"))
      dns_push_u32(out, dns_duration_u32_secs(retry, "retry"))
      dns_push_u32(out, dns_duration_u32_secs(expire, "expire"))
      dns_push_u32(out, dns_duration_u32_secs(minimum, "minimum"))
    }
    CAA(critical~, tag~, value~) => {
      let tag_bytes = @utf8.encode(tag[:])
      if tag_bytes.length() == 0 || tag_bytes.length() > 255 {
        raise dns_error(
          InvalidResponse,
          "encode_response",
          "",
          detail="CAA tag length out of range 1..255",
        )
      }
      out.push(if critical { b'\x80' } else { b'\x00' })
      out.push(tag_bytes.length().to_byte())
      for b in tag_bytes {
        out.push(b)
      }
      for b in @utf8.encode(value[:]) {
        out.push(b)
      }
    }
    NAPTR(order~, preference~, flags~, service~, regexp~, replacement~) => {
      if order < 0 || order > 65535 || preference < 0 || preference > 65535 {
        raise dns_error(
          InvalidResponse,
          "encode_response",
          "",
          detail="NAPTR order and preference must be in 0..65535",
        )
      }
      dns_push_u16(out, order.to_uint16())
      dns_push_u16(out, preference.to_uint16())
      for text in [flags, service, regexp] {
        let bytes = @utf8.encode(text[:])
        if bytes.length() > 255 {
          raise dns_error(
            InvalidResponse,
            "encode_response",
            "",
            detail="NAPTR character-string exceeds 255 bytes",
          )
        }
        out.push(bytes.length().to_byte())
        for b in bytes {
          out.push(b)
        }
      }
      dns_encode_wire_name(out, replacement.as_string()[:], "encode_response")
    }
    TLSA(cert_usage~, selector~, matching_type~, data~) => {
      if cert_usage < 0 ||
        cert_usage > 255 ||
        selector < 0 ||
        selector > 255 ||
        matching_type < 0 ||
        matching_type > 255 {
        raise dns_error(
          InvalidResponse,
          "encode_response",
          "",
          detail="TLSA usage, selector and matching type must be in 0..255",
        )
      }
      out.push(cert_usage.to_byte())
      out.push(selector.to_byte())
      out.push(matching_type.to_byte())
      for b in data {
        out.push(b)
      }
    }
  }
  out
}

///|
/// Encode a standard RFC 1035 DNS query packet for `(name, record_type)`.
pub fn DnsMessage::encode_query(
  id : UInt16,
  name : StringView,
  record_type : DnsRecordType,
  recursion_desired~ : Bool = true,
) -> Bytes raise DnsError {
  if name.length() == 0 {
    raise dns_error(
      BadName,
      "encode_query",
      "",
      record_type~,
      detail="query domain name must not be empty",
    )
  }
  let buf : Array[Byte] = []
  dns_push_u16(buf, id)
  let flags : UInt16 = if recursion_desired { 0x0100 } else { 0x0000 }
  dns_push_u16(buf, flags)
  dns_push_u16(buf, 1) // QDCOUNT
  dns_push_u16(buf, 0) // ANCOUNT
  dns_push_u16(buf, 0) // NSCOUNT
  dns_push_u16(buf, 0) // ARCOUNT
  dns_encode_wire_name(buf, name, "encode_query")
  dns_push_u16(buf, dns_record_type_to_u16(record_type))
  dns_push_u16(buf, DNS_CLASS_IN)
  Bytes::from_array(buf[:])
}

///|
/// Encode this DnsMessage as an RFC 1035 DNS wire response packet supporting
/// `A`, `AAAA`, `CNAME`, `TXT`, `MX`, `SRV`, `NS`, `PTR`, `SOA`, `CAA`, `NAPTR` and `TLSA` records.
pub fn DnsMessage::encode_response(self : DnsMessage) -> Bytes raise DnsError {
  if self.questions.length() > 65535 || self.answers.length() > 65535 {
    raise dns_error(
      InvalidResponse,
      "encode_response",
      "",
      detail="DNS section count exceeds 65535",
    )
  }
  if self.rcode < 0 || self.rcode > 15 {
    raise dns_error(
      InvalidResponse,
      "encode_response",
      "",
      detail="DNS RCODE out of range 0..15: \{self.rcode}",
    )
  }
  let buf : Array[Byte] = []
  dns_push_u16(buf, self.id)
  let mut flags = 0x8000 | (self.rcode & 0x0F)
  if self.recursion_desired {
    flags = flags | 0x0100
  }
  if self.recursion_available {
    flags = flags | 0x0080
  }
  dns_push_u16(buf, flags.to_uint16())
  dns_push_u16(buf, self.questions.length().to_uint16())
  dns_push_u16(buf, self.answers.length().to_uint16())
  dns_push_u16(buf, 0) // NSCOUNT
  dns_push_u16(buf, 0) // ARCOUNT
  for q in self.questions {
    dns_encode_wire_name(buf, q.name[:], "encode_response")
    dns_push_u16(buf, dns_record_type_to_u16(q.record_type))
    dns_push_u16(buf, DNS_CLASS_IN)
  }
  let owner_name = if self.questions.length() > 0 {
    self.questions[0].name
  } else {
    "."
  }
  for ans in self.answers {
    dns_encode_wire_name(buf, owner_name[:], "encode_response")
    dns_push_u16(buf, dns_record_type_to_u16(ans.record_type()))
    dns_push_u16(buf, DNS_CLASS_IN)
    dns_push_u32(buf, 60U) // TTL
    let rdata = dns_encode_rdata(ans)
    if rdata.length() > 65535 {
      raise dns_error(
        InvalidResponse,
        "encode_response",
        owner_name,
        detail="DNS RDATA exceeds 65535 bytes",
      )
    }
    dns_push_u16(buf, rdata.length().to_uint16())
    for b in rdata {
      buf.push(b)
    }
  }
  Bytes::from_array(buf[:])
}

///|
fn dns_decode_record(
  packet : BytesView,
  rtype_u16 : UInt16,
  rdata_start : Int32,
  rdata_end : Int32,
) -> DnsRecord? raise DnsError {
  let rdlen = rdata_end - rdata_start
  match dns_record_type_from_u16(rtype_u16) {
    None => None
    Some(A) => {
      if rdlen != 4 {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          record_type=A,
          detail="A record RDLENGTH must be 4, got \{rdlen}",
        )
      }
      let ip = Ipv4Address::from_bytes(packet[rdata_start:rdata_end]) catch {
        e =>
          raise dns_error(
            InvalidResponse,
            "decode",
            "",
            record_type=A,
            detail=e.message(),
          )
      }
      Some(A(ip))
    }
    Some(AAAA) => {
      if rdlen != 16 {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          record_type=AAAA,
          detail="AAAA record RDLENGTH must be 16, got \{rdlen}",
        )
      }
      let ip = Ipv6Address::from_bytes(packet[rdata_start:rdata_end]) catch {
        e =>
          raise dns_error(
            InvalidResponse,
            "decode",
            "",
            record_type=AAAA,
            detail=e.message(),
          )
      }
      Some(AAAA(ip))
    }
    Some(CNAME) => {
      let (name, next_off) = dns_decode_wire_name(packet, rdata_start)
      if next_off != rdata_end {
        raise dns_error(
          InvalidResponse,
          "decode",
          name,
          record_type=CNAME,
          detail="CNAME RDATA trailing bytes",
        )
      }
      Some(CNAME(target=dns_parse_domain(name)))
    }
    Some(NS) => {
      let (name, next_off) = dns_decode_wire_name(packet, rdata_start)
      if next_off != rdata_end {
        raise dns_error(
          InvalidResponse,
          "decode",
          name,
          record_type=NS,
          detail="NS RDATA trailing bytes",
        )
      }
      Some(NS(host=dns_parse_domain(name)))
    }
    Some(PTR) => {
      let (name, next_off) = dns_decode_wire_name(packet, rdata_start)
      if next_off != rdata_end || name.length() == 0 {
        raise dns_error(
          InvalidResponse,
          "decode",
          name,
          record_type=PTR,
          detail="invalid PTR RDATA",
        )
      }
      Some(PTR(host=name))
    }
    Some(MX) => {
      if rdlen < 3 {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          record_type=MX,
          detail="MX RDATA too short: \{rdlen}",
        )
      }
      let priority = dns_read_u16(packet, rdata_start).to_int()
      let (exchange, next_off) = dns_decode_wire_name(packet, rdata_start + 2)
      if next_off != rdata_end {
        raise dns_error(
          InvalidResponse,
          "decode",
          exchange,
          record_type=MX,
          detail="MX RDATA trailing bytes",
        )
      }
      Some(MX(priority~, exchange=dns_parse_domain(exchange)))
    }
    Some(TXT) => {
      if rdlen == 0 {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          record_type=TXT,
          detail="TXT RDATA must not be empty",
        )
      }
      let chunks : Array[String] = []
      let mut pos = rdata_start
      while pos < rdata_end {
        let slen = packet[pos].to_int()
        if pos + 1 + slen > rdata_end {
          raise dns_error(
            InvalidResponse,
            "decode",
            "",
            record_type=TXT,
            detail="TXT character-string exceeds RDLENGTH",
          )
        }
        let s = @utf8.decode(packet[pos + 1:pos + 1 + slen]) catch {
          _ =>
            raise dns_error(
              InvalidResponse,
              "decode",
              "",
              record_type=TXT,
              detail="invalid UTF-8 in TXT chunk",
            )
        }
        chunks.push(s)
        pos = pos + 1 + slen
      }
      Some(TXT(chunks~))
    }
    Some(SRV) => {
      if rdlen < 7 {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          record_type=SRV,
          detail="SRV RDATA too short: \{rdlen}",
        )
      }
      let priority = dns_read_u16(packet, rdata_start).to_int()
      let weight = dns_read_u16(packet, rdata_start + 2).to_int()
      let port = dns_read_u16(packet, rdata_start + 4).to_int()
      let (target, next_off) = dns_decode_wire_name(packet, rdata_start + 6)
      if next_off != rdata_end {
        raise dns_error(
          InvalidResponse,
          "decode",
          target,
          record_type=SRV,
          detail="SRV RDATA trailing bytes",
        )
      }
      Some(SRV(priority~, weight~, port~, target=dns_parse_domain(target)))
    }
    Some(SOA) => {
      let (primary_str, pos1) = dns_decode_wire_name(packet, rdata_start)
      if pos1 > rdata_end {
        raise dns_error(
          InvalidResponse,
          "decode",
          primary_str,
          record_type=SOA,
          detail="SOA primary name exceeds RDLENGTH",
        )
      }
      let (admin_str, pos2) = dns_decode_wire_name(packet, pos1)
      if pos2 + 20 != rdata_end {
        raise dns_error(
          InvalidResponse,
          "decode",
          primary_str,
          record_type=SOA,
          detail="SOA RDATA length mismatch",
        )
      }
      let serial = dns_read_u32(packet, pos2)
      let refresh = @Concurrent.Duration::seconds(
        dns_read_u32(packet, pos2 + 4).to_int64(),
      )
      let retry = @Concurrent.Duration::seconds(
        dns_read_u32(packet, pos2 + 8).to_int64(),
      )
      let expire = @Concurrent.Duration::seconds(
        dns_read_u32(packet, pos2 + 12).to_int64(),
      )
      let minimum = @Concurrent.Duration::seconds(
        dns_read_u32(packet, pos2 + 16).to_int64(),
      )
      Some(
        SOA(
          primary=dns_parse_domain(primary_str),
          admin=admin_str,
          serial~,
          refresh~,
          retry~,
          expire~,
          minimum~,
        ),
      )
    }
    Some(CAA) => {
      if rdlen < 2 {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          record_type=CAA,
          detail="CAA RDATA too short: \{rdlen}",
        )
      }
      let flag = packet[rdata_start].to_int()
      let tag_len = packet[rdata_start + 1].to_int()
      if tag_len == 0 || 2 + tag_len > rdlen {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          record_type=CAA,
          detail="CAA tag length out of bounds",
        )
      }
      let tag = @utf8.decode(packet[rdata_start + 2:rdata_start + 2 + tag_len]) catch {
        _ =>
          raise dns_error(
            InvalidResponse,
            "decode",
            "",
            record_type=CAA,
            detail="invalid UTF-8 in CAA tag",
          )
      }
      let value = @utf8.decode(packet[rdata_start + 2 + tag_len:rdata_end]) catch {
        _ =>
          raise dns_error(
            InvalidResponse,
            "decode",
            "",
            record_type=CAA,
            detail="invalid UTF-8 in CAA value",
          )
      }
      Some(CAA(critical=(flag & 0x80) != 0, tag~, value~))
    }
    Some(NAPTR) => {
      if rdlen < 8 {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          record_type=NAPTR,
          detail="NAPTR RDATA too short: \{rdlen}",
        )
      }
      let order = dns_read_u16(packet, rdata_start).to_int()
      let preference = dns_read_u16(packet, rdata_start + 2).to_int()
      let texts : Array[String] = []
      let mut pos = rdata_start + 4
      for _ in 0..<3 {
        if pos >= rdata_end || pos + 1 + packet[pos].to_int() > rdata_end {
          raise dns_error(
            InvalidResponse,
            "decode",
            "",
            record_type=NAPTR,
            detail="NAPTR character-string exceeds RDLENGTH",
          )
        }
        let slen = packet[pos].to_int()
        let s = @utf8.decode(packet[pos + 1:pos + 1 + slen]) catch {
          _ =>
            raise dns_error(
              InvalidResponse,
              "decode",
              "",
              record_type=NAPTR,
              detail="invalid UTF-8 in NAPTR character-string",
            )
        }
        texts.push(s)
        pos = pos + 1 + slen
      }
      let (replacement, next_off) = dns_decode_wire_name(packet, pos)
      if next_off != rdata_end {
        raise dns_error(
          InvalidResponse,
          "decode",
          replacement,
          record_type=NAPTR,
          detail="NAPTR RDATA trailing bytes",
        )
      }
      let replacement = if replacement.length() == 0 {
        "."
      } else {
        replacement
      }
      Some(
        NAPTR(
          order~,
          preference~,
          flags=texts[0],
          service=texts[1],
          regexp=texts[2],
          replacement=dns_parse_domain(replacement),
        ),
      )
    }
    Some(TLSA) => {
      if rdlen < 4 {
        raise dns_error(
          InvalidResponse,
          "decode",
          "",
          record_type=TLSA,
          detail="TLSA RDATA too short: \{rdlen}",
        )
      }
      Some(
        TLSA(
          cert_usage=packet[rdata_start].to_int(),
          selector=packet[rdata_start + 1].to_int(),
          matching_type=packet[rdata_start + 2].to_int(),
          data=packet[rdata_start + 3:rdata_end].to_owned(),
        ),
      )
    }
  }
}

///|
/// Decode an RFC 1035 DNS wire packet (header, questions, and answers) with
/// strict bounds checking and a 64-hop compression pointer cycle guard.
pub fn DnsMessage::decode(packet : BytesView) -> DnsMessage raise DnsError {
  if packet.length() < 12 {
    raise dns_error(
      InvalidResponse,
      "decode",
      "",
      detail="DNS packet shorter than 12-byte header (\{packet.length()} bytes)",
    )
  }
  let id = dns_read_u16(packet, 0)
  let flags = dns_read_u16(packet, 2).to_int()
  let qdcount = dns_read_u16(packet, 4).to_int()
  let ancount = dns_read_u16(packet, 6).to_int()
  let is_response = (flags & 0x8000) != 0
  let recursion_desired = (flags & 0x0100) != 0
  let recursion_available = (flags & 0x0080) != 0
  let rcode = flags & 0x000F

  let mut off = 12
  let questions : Array[DnsQuestion] = []
  for _i = 0; _i < qdcount; _i = _i + 1 {
    let (qname, next_off) = dns_decode_wire_name(packet, off)
    let qtype_u16 = dns_read_u16(packet, next_off)
    let _qclass = dns_read_u16(packet, next_off + 2)
    let record_type = match dns_record_type_from_u16(qtype_u16) {
      Some(rt) => rt
      None =>
        raise dns_error(
          InvalidResponse,
          "decode",
          qname,
          detail="unsupported DNS question QTYPE=\{qtype_u16}",
        )
    }
    questions.push({ name: qname, record_type, })
    off = next_off + 4
  }

  let answers : Array[DnsRecord] = []
  for _i = 0; _i < ancount; _i = _i + 1 {
    let (_owner, next_off) = dns_decode_wire_name(packet, off)
    if next_off + 10 > packet.length() {
      raise dns_error(
        InvalidResponse,
        "decode",
        "",
        detail="truncated DNS answer resource record header",
      )
    }
    let rtype_u16 = dns_read_u16(packet, next_off)
    let _rclass = dns_read_u16(packet, next_off + 2)
    let _ttl = dns_read_u32(packet, next_off + 4)
    let rdlength = dns_read_u16(packet, next_off + 8).to_int()
    let rdata_start = next_off + 10
    let rdata_end = rdata_start + rdlength
    if rdata_end > packet.length() {
      raise dns_error(
        InvalidResponse,
        "decode",
        "",
        detail="DNS answer RDLENGTH (\{rdlength}) exceeds packet bounds",
      )
    }
    if dns_decode_record(packet, rtype_u16, rdata_start, rdata_end) is Some(rec) {
      answers.push(rec)
    }
    off = rdata_end
  }

  {
    id,
    is_response,
    rcode,
    recursion_desired,
    recursion_available,
    questions,
    answers,
  }
}

///|
fn dns_rcode_to_error(
  rcode : Int32,
  method_name : String,
  hostname : String,
  record_type : DnsRecordType,
) -> DnsError {
  match rcode {
    1 =>
      dns_error(
        FormatError,
        method_name,
        hostname,
        record_type~,
        detail="DNS FORMERR (RCODE=1)",
      )
    2 =>
      dns_error(
        ServerFailure,
        method_name,
        hostname,
        record_type~,
        detail="DNS SERVFAIL (RCODE=2)",
      )
    3 =>
      dns_error(
        NotFound,
        method_name,
        hostname,
        record_type~,
        detail="DNS NXDOMAIN (RCODE=3)",
      )
    5 =>
      dns_error(
        Refused,
        method_name,
        hostname,
        record_type~,
        detail="DNS REFUSED (RCODE=5)",
      )
    _ =>
      dns_error(
        Unknown,
        method_name,
        hostname,
        record_type~,
        detail="DNS error RCODE=\{rcode}",
      )
  }
}

///|
/// True when two endpoints have the same port and (IPv4-mapped-normalized) address.
fn dns_same_endpoint(a : InetAddress, b : InetAddress) -> Bool {
  a.port() == b.port() &&
  a.address().to_canonical().without_zone() ==
  b.address().to_canonical().without_zone()
}

///|
fn IpAddress::without_zone(self : IpAddress) -> IpAddress {
  match self {
    V4(_) => self
    V6(v6) => V6(v6.without_zone())
  }
}

///|
/// True when `packet` has a full header, the QR (response) bit, and id `tx_id`.
fn dns_raw_is_response_to(packet : BytesView, tx_id : UInt16) -> Bool {
  packet.length() >= 12 &&
  (packet[2].to_int() & 0x80) != 0 &&
  ((packet[0].to_int() << 8) | packet[1].to_int()) == tx_id.to_int()
}

///|
/// True when the TC (truncation) header bit is set.
fn dns_raw_is_truncated(packet : BytesView) -> Bool {
  packet.length() >= 12 && (packet[2].to_int() & 0x02) != 0
}

///|
/// True when `msg` has no question section or echoes `(name, record_type)`,
/// comparing names case-insensitively and ignoring a trailing dot.
fn dns_question_matches(
  msg : DnsMessage,
  name : String,
  record_type : DnsRecordType,
) -> Bool {
  fn norm(s : String) -> String {
    let lower = s.to_lower()
    if lower.length() > 1 && lower.has_suffix(".") {
      lower[:lower.length() - 1].to_owned()
    } else {
      lower
    }
  }

  match msg.questions {
    [] => true
    [q, ..] => q.record_type == record_type && norm(q.name) == norm(name)
  }
}

///|
/// Send `query` to `nameserver` over TCP with the RFC 1035 section 4.2.2 two-byte
/// length prefix and return the raw response message.
async fn dns_tcp_exchange(
  nameserver : SocketAddress,
  query : Bytes,
  method_name : String,
  host_str : String,
  record_type : DnsRecordType,
) -> @Concurrent.Outcome[Bytes, DnsError] noraise {
  fn fail(reason : DnsErrorReason, detail : String) -> DnsError {
    dns_error(reason, method_name, host_str, record_type~, detail~)
  }

  let sock = match Socket::connect(nameserver.host, nameserver.port) {
    Success(s) => s
    Failure(UnsupportedError(msg)) => return Failure(fail(Unsupported, msg))
    Failure(e) | FailureWithCleanup(e, _) =>
      return Failure(fail(Temporary, "TCP fallback failed: \{e.message()}"))
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  defer sock.close()
  let framed = Bytes::makei(query.length() + 2, i => {
    if i == 0 {
      ((query.length() >> 8) & 0xFF).to_byte()
    } else if i == 1 {
      (query.length() & 0xFF).to_byte()
    } else {
      query[i - 2]
    }
  })
  match sock.write(framed) {
    Success(_) => ()
    Failure(e) | FailureWithCleanup(e, _) =>
      return Failure(fail(Temporary, "TCP fallback failed: \{e.message()}"))
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  let buf : Array[Byte] = []
  let mut need = -1
  while need < 0 || buf.length() < need {
    if need < 0 && buf.length() >= 2 {
      need = 2 + ((buf[0].to_int() << 8) | buf[1].to_int())
      continue
    }
    match sock.read() {
      Success(Some(chunk)) =>
        for b in chunk {
          buf.push(b)
        }
      Success(None) =>
        return Failure(
          fail(
            InvalidResponse,
            "TCP DNS connection closed after \{buf.length()} bytes",
          ),
        )
      Failure(e) | FailureWithCleanup(e, _) =>
        return Failure(fail(Temporary, "TCP fallback failed: \{e.message()}"))
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      Defect(d) => return Defect(d)
    }
  }
  Success(Bytes::from_array(buf[2:need]))
}

///|
/// Create a live RFC 1035 UDP `DnsResolver` querying `nameserver` over an
/// ephemeral `DatagramSocket`, governed by `timeout` (default 2 seconds) and
/// optional `clock`. Datagrams that do not come from `nameserver`, do not carry the
/// query id, or do not echo the question are ignored. A truncated (TC=1) answer is
/// retried over TCP to the same name server within the same `timeout`.
pub fn DnsResolver::udp(
  nameserver : SocketAddress,
  timeout~ : @Concurrent.Duration = @Concurrent.Duration::seconds(2L),
  clock? : @Async.AsyncClock,
) -> DnsResolver {
  // RFC 5452 section 9.2: transaction ids must be unpredictable, otherwise an
  // off-path attacker can race forged answers (cache poisoning). The shared
  // generator is ChaCha8 seeded from platform entropy.
  let alloc_tx_id = () => (@random.uint32() & 0xFFFFU).to_uint16()
  let udp_query : async (String, DomainName, DnsRecordType) -> @Concurrent.Outcome[
    Array[DnsRecord],
    DnsError,
  ] noraise = (method_name, domain, record_type) => {
    let host_str = domain.as_string()
    let ns_inet = InetAddress::from_ip_string(
      nameserver.host[:],
      nameserver.port,
    ) catch {
      e =>
        return Failure(
          dns_error(
            BadName,
            method_name,
            nameserver.to_string(),
            record_type~,
            detail=e.message(),
          ),
        )
    }
    let tx_id = alloc_tx_id()
    let query_bytes = DnsMessage::encode_query(tx_id, host_str[:], record_type) catch {
      err => return Failure(err)
    }
    let bind_host = match ns_inet {
      V4(v4) => if v4.address.is_loopback() { "127.0.0.1" } else { "0.0.0.0" }
      V6(v6) => if v6.address.is_loopback() { "::1" } else { "::" }
    }
    let sock = match DatagramSocket::bind(host=bind_host, port=0) {
      Success(s) => s
      Failure(DatagramUnsupportedError(msg)) =>
        return Failure(
          dns_error(
            Unsupported,
            method_name,
            host_str,
            record_type~,
            detail=msg,
          ),
        )
      Failure(e) =>
        return Failure(
          dns_error(
            Temporary,
            method_name,
            host_str,
            record_type~,
            detail=e.message(),
          ),
        )
      FailureWithCleanup(e, c) =>
        return FailureWithCleanup(
          dns_error(
            Temporary,
            method_name,
            host_str,
            record_type~,
            detail=e.message(),
          ),
          c,
        )
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      Defect(d) => return Defect(d)
    }
    defer sock.close()
    match sock.send(query_bytes, ns_inet) {
      Success(_) => ()
      Failure(DatagramUnsupportedError(msg)) =>
        return Failure(
          dns_error(
            Unsupported,
            method_name,
            host_str,
            record_type~,
            detail=msg,
          ),
        )
      Failure(e) =>
        return Failure(
          dns_error(
            Temporary,
            method_name,
            host_str,
            record_type~,
            detail=e.message(),
          ),
        )
      FailureWithCleanup(e, c) =>
        return FailureWithCleanup(
          dns_error(
            Temporary,
            method_name,
            host_str,
            record_type~,
            detail=e.message(),
          ),
          c,
        )
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      Defect(d) => return Defect(d)
    }
    let waited = @Async.timeout(
      timeout,
      async fn() {
        while true {
          match sock.receive(max_len=4096) {
            Success(pkt) => {
              // Ignore datagrams that are not a response to this query from the
              // configured name server (stray, spoofed, or garbage packets) instead
              // of failing the whole lookup on them (RFC 5452 section 9.1).
              if !dns_same_endpoint(pkt.address, ns_inet) ||
                !dns_raw_is_response_to(pkt.payload[:], tx_id) {
                continue
              }
              let via_tcp = dns_raw_is_truncated(pkt.payload[:])
              let wire : Bytes = if via_tcp {
                // TC=1: the UDP answer is incomplete, retry over TCP (RFC 7766).
                match
                  dns_tcp_exchange(
                    nameserver, query_bytes, method_name, host_str, record_type,
                  ) {
                  Success(bytes) => bytes
                  Failure(e) => return Failure(e)
                  FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
                  Interrupted(r) => return Interrupted(r)
                  InterruptedWithCleanup(r, c) =>
                    return InterruptedWithCleanup(r, c)
                  Defect(d) => return Defect(d)
                }
              } else {
                pkt.payload
              }
              let msg = DnsMessage::decode(wire[:]) catch {
                err => {
                  // A malformed UDP datagram that merely carries the right id
                  // (stray or forged) must not abort the lookup: keep waiting
                  // for the genuine answer. A TCP answer is the final word.
                  if via_tcp {
                    return Failure(err)
                  }
                  continue
                }
              }
              if !msg.is_response ||
                msg.id != tx_id ||
                !dns_question_matches(msg, host_str, record_type) {
                if via_tcp {
                  return Failure(
                    dns_error(
                      InvalidResponse,
                      method_name,
                      host_str,
                      record_type~,
                      detail="TCP DNS response does not match the query",
                    ),
                  )
                }
                continue
              }
              if msg.rcode == 0 {
                return Success(msg.answers)
              } else {
                return Failure(
                  dns_rcode_to_error(
                    msg.rcode,
                    method_name,
                    host_str,
                    record_type,
                  ),
                )
              }
            }
            Failure(DatagramUnsupportedError(msg)) =>
              return Failure(
                dns_error(
                  Unsupported,
                  method_name,
                  host_str,
                  record_type~,
                  detail=msg,
                ),
              )
            Failure(e) =>
              return Failure(
                dns_error(
                  Temporary,
                  method_name,
                  host_str,
                  record_type~,
                  detail=e.message(),
                ),
              )
            FailureWithCleanup(e, c) =>
              return FailureWithCleanup(
                dns_error(
                  Temporary,
                  method_name,
                  host_str,
                  record_type~,
                  detail=e.message(),
                ),
                c,
              )
            Interrupted(r) => return Interrupted(r)
            InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
            Defect(d) => return Defect(d)
          }
        }
        Failure(dns_error(Unknown, method_name, host_str, record_type~))
      },
      clock?,
    )
    match waited {
      Interrupted(TimedOut(_)) | InterruptedWithCleanup(TimedOut(_), _) =>
        Failure(
          dns_error(
            Timeout,
            method_name,
            host_str,
            record_type~,
            detail="UDP DNS query to \{nameserver.to_string()} timed out",
          ),
        )
      other => other
    }
  }
  let lookup_fn : async (DomainName, IpFamily?) -> @Concurrent.Outcome[
    Array[IpAddress],
    DnsError,
  ] noraise = (domain, family) => {
    match family {
      Some(IPv4) =>
        match udp_query("lookup", domain, A) {
          Success(recs) => {
            let ips : Array[IpAddress] = []
            for r in recs {
              match r {
                A(v4) => ips.push(V4(v4))
                _ => ()
              }
            }
            Success(ips)
          }
          Failure(e) => Failure(e)
          FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
          Interrupted(r) => Interrupted(r)
          InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
          Defect(d) => Defect(d)
        }
      Some(IPv6) =>
        match udp_query("lookup", domain, AAAA) {
          Success(recs) => {
            let ips : Array[IpAddress] = []
            for r in recs {
              match r {
                AAAA(v6) => ips.push(V6(v6))
                _ => ()
              }
            }
            Success(ips)
          }
          Failure(e) => Failure(e)
          FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
          Interrupted(r) => Interrupted(r)
          InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
          Defect(d) => Defect(d)
        }
      None => {
        let ips : Array[IpAddress] = []
        let mut first_err : DnsError? = None
        match udp_query("lookup", domain, A) {
          Success(recs) =>
            for r in recs {
              match r {
                A(v4) => ips.push(V4(v4))
                _ => ()
              }
            }
          Failure(e) => first_err = Some(e)
          FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
          Defect(d) => return Defect(d)
        }
        match udp_query("lookup", domain, AAAA) {
          Success(recs) =>
            for r in recs {
              match r {
                AAAA(v6) => ips.push(V6(v6))
                _ => ()
              }
            }
          Failure(e) => if first_err is None { first_err = Some(e) }
          FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
          Defect(d) => return Defect(d)
        }
        if ips.length() > 0 {
          Success(ips)
        } else {
          match first_err {
            Some(e) => Failure(e)
            None => Success([])
          }
        }
      }
    }
  }
  let resolve_fn : async (DomainName, DnsRecordType) -> @Concurrent.Outcome[
    Array[DnsRecord],
    DnsError,
  ] noraise = (domain, rtype) => udp_query("resolve", domain, rtype)
  DnsResolver::make(lookup=lookup_fn, resolve=resolve_fn)
}
