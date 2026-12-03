///|
fn[A, E] deep_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
fn domain_or_err(input : String) -> String {
  @Net.DomainName::from_string(input[:]).to_string() catch {
    _ => "<invalid>"
  }
}

///|
test "Net/deep IDNA: RFC 3492 section 7.1 Punycode sample strings encode and decode" {
  // (unicode label, RFC 3492 encoding lowercased; basic code points are folded to
  // lowercase by IDNA, which leaves the generalized variable-length digits unchanged)
  let vectors : Array[(String, String)] = [
    (
      "\u{644}\u{64A}\u{647}\u{645}\u{627}\u{628}\u{62A}\u{643}\u{644}\u{645}\u{648}\u{634}\u{639}\u{631}\u{628}\u{64A}\u{61F}",
      "egbpdaj6bu4bxfgehfvwxn",
    ),
    ("他们为什么不说中文", "ihqwcrb4cv8a8dqg056pqjye"),
    ("他們爲什麽不說中文", "ihqwctvzc91f659drss3x8bo0yb"),
    ("Pročprostěnemluvíčesky", "proprostnemluvesky-uyb24dma41a"),
    (
      "למההםפשוטלאמדבריםעברית", "4dbcagdahymbxekheh6e0a7fei0b",
    ),
    (
      "なぜみんな日本語を話してくれないのか", "n8jok5ay5dzabd5bym9f0cm5685rrjetr6pdxa",
    ),
    (
      "почемужеонинеговорятпорусски", "b1abfaaepdrnnbgefbadotcwatmq2g4l",
    ),
    (
      "PorquénopuedensimplementehablarenEspañol", "porqunopuedensimplementehablarenespaol-fmd56a",
    ),
    (
      "TạisaohọkhôngthểchỉnóitiếngViệt", "tisaohkhngthchnitingvit-kjcr8268qyxafd2f1b9g",
    ),
    ("3年B組金八先生", "3b-ww4c5e180e575a65lsy2b"),
    (
      "安室奈美恵-with-SUPER-MONKEYS", "-with-super-monkeys-pc58ag80a8qai00g7n9n",
    ),
    (
      "Hello-Another-Way-それぞれの場所", "hello-another-way--fc4qua05auwb3674vfr0b",
    ),
    ("ひとつ屋根の下2", "2-u9tlzr9756bt3uc0v"),
    ("MajiでKoiする5秒前", "majikoi5-783gue6qz075azm5e"),
    ("パフィーdeルンバ", "de-jg4avhby1noc0d"),
    ("そのスピードで", "d9juau41awczczp"),
  ]
  for v in vectors {
    let (unicode, encoded) = v
    let expected = "xn--\{encoded}.example"
    // Unicode -> A-label
    assert_eq(domain_or_err("\{unicode}.example"), expected)
    // A-label (any case) validates and normalizes to the same lowercase name
    assert_eq(domain_or_err("XN--\{encoded.to_upper()}.example"), expected)
    assert_eq(domain_or_err(expected), expected)
  }
}

///|
test "Net/deep IDNA: invalid Punycode, fullwidth xn-- labels, and oversized labels" {
  // Malformed or non-canonical A-labels are rejected, never aborting
  let bad = [
    "xn--", "xn--a", "xn--abc", "xn--a-.com", "xn--99999999999999999999.com", "xn--zzzzzzzzzzzzzzzzzzzzzzzzzzzzz.com",
    "xn--egbpdaj6bu4bxfgehfvwx!.com", "xn--ls8h-.com", "xn--bcher-kva-.com",
  ]
  for input in bad {
    assert_eq(domain_or_err(input), "<invalid>")
  }
  // A-labels are case-insensitive and normalize to lowercase
  assert_eq(domain_or_err("xn--Bcher-KVA.com"), "xn--bcher-kva.com")
  // Fullwidth forms fold to ASCII; a resulting xn-- label must still be valid
  assert_eq(domain_or_err("ｘｎ--bcher-kva.com"), "xn--bcher-kva.com")
  assert_eq(domain_or_err("ｘｎ--abc.com"), "<invalid>")
  assert_eq(domain_or_err("ＥＸＡＭＰＬＥ．ｃｏｍ"), "example.com")
  // Ideographic full stop separators
  assert_eq(domain_or_err("bücher。example"), "xn--bcher-kva.example")
  // A huge non-ASCII label is rejected up front (no quadratic Punycode run)
  assert_eq(domain_or_err("ü".repeat(20000) + ".com"), "<invalid>")
  assert_eq(domain_or_err("ü".repeat(59) + ".com"), "<invalid>")
  // 63-octet A-label boundary: "a"x55 + "ü" encodes to exactly 63 octets
  let at_limit = domain_or_err("a".repeat(55) + "ü.com")
  assert_eq(at_limit.length(), 63 + ".com".length())
  assert_true(at_limit.has_prefix("xn--" + "a".repeat(55) + "-"))
  assert_eq(domain_or_err(at_limit), at_limit)
  assert_eq(domain_or_err("a".repeat(56) + "ü.com"), "<invalid>")
}

///|
test "Net/deep IDNA: Punycode round-trip property over random BMP labels" {
  let gen_cp = @Testing.Gen::frequency(
    [
      (4, @Testing.Gen::char_range(0x61, 0x7A)),
      (1, @Testing.Gen::char_range(0x30, 0x39)),
      (3, @Testing.Gen::char_range(0xE0, 0xFE)),
      (3, @Testing.Gen::char_range(0x3041, 0x3093)),
      (2, @Testing.Gen::char_range(0x4E00, 0x4FFF)),
      (2, @Testing.Gen::char_range(0x0430, 0x044F)),
    ][:],
  )
  let gen_label = @Testing.Gen::string_of(gen_cp, max_len=12).filter(s => {
    s.length() > 0
  })
  let report = @Testing.check(gen_label, runs=300, seed=0x1D7A_0001UL, label => {
    let input = "\{label}.example"
    let first = domain_or_err(input)
    if first == "<invalid>" {
      // only possible when the label became purely numeric-free invalid ASCII
      return false
    }
    // normalizing an already-normalized name is the identity
    domain_or_err(first) == first &&
    first.has_suffix(".example") &&
    // every label is lowercase ASCII LDH
    first.to_lower().iter().all(c => c.to_int() < 128 && c.to_int() != 32) &&
    first.to_lower() == first
  })
  assert_true(report.is_passed())
}

///|
test "Net/deep IPv6: RFC 4291 text forms and RFC 5952 canonical output" {
  let table : Array[(String, String)] = [
    ("::", "::"),
    ("::1", "::1"),
    ("0:0:0:0:0:0:0:1", "::1"),
    ("1::", "1::"),
    ("2001:DB8:0:0:8:800:200C:417A", "2001:db8::8:800:200c:417a"),
    ("FF01:0:0:0:0:0:0:101", "ff01::101"),
    ("2001:0db8:0000:0000:0000:0000:0000:0001", "2001:db8::1"),
    // 4.2.2: a single zero group is never shortened to ::
    ("2001:db8:0:1:1:1:1:1", "2001:db8:0:1:1:1:1:1"),
    ("1:2:3:4:5:6:7::", "1:2:3:4:5:6:7:0"),
    ("::2:3:4:5:6:7:8", "0:2:3:4:5:6:7:8"),
    // 4.2.3: the longest run wins; ties go to the first run
    ("2001:0:0:1:0:0:0:1", "2001:0:0:1::1"),
    ("2001:db8:0:0:1:0:0:1", "2001:db8::1:0:0:1"),
    ("0:0:1:0:0:1:0:0", "::1:0:0:1:0:0"),
    // 4.3: lowercase
    (
      "ABCD:EF01:2345:6789:ABCD:EF01:2345:6789", "abcd:ef01:2345:6789:abcd:ef01:2345:6789",
    ),
    // 5: IPv4-mapped addresses use the dotted quad
    ("::FFFF:129.144.52.38", "::ffff:129.144.52.38"),
    ("0:0:0:0:0:ffff:7f00:1", "::ffff:127.0.0.1"),
    // embedded IPv4 tails in other positions
    ("::13.1.68.3", "::d01:4403"),
    ("1:2:3:4:5:6:1.2.3.4", "1:2:3:4:5:6:102:304"),
    ("64:ff9b::192.0.2.33", "64:ff9b::c000:221"),
  ]
  for row in table {
    let (input, canonical) = row
    let parsed = @Net.Ipv6Address::parse(input[:])
    assert_eq(parsed.to_string(), canonical)
    // canonical output parses back to the same address
    assert_eq(@Net.Ipv6Address::parse(canonical[:]), parsed)
  }
}

///|
test "Net/deep IPv6/IPv4: malformed literals are rejected without aborting" {
  let bad_v6 = [
    "", ":", ":::", "1:::2", ":1::2", "1::2:", "1::2::3", "1:2:3:4:5:6:7:8:9", "1:2:3:4:5:6:7",
    "12345::", "g::1", "1:2:3:4:5:6::1.2.3.4", "1.2.3.4::", "::1.2.3", "::01.2.3.4",
    "::256.0.0.1", "::1.2.3.4:5", "::1.2.3.4.5", "[::1]", "::1 ", " ::1", "fe80::1%",
    "fe80::1%eth0", "::ffff:1.2.3.4%1", "1:2:3:4:5:6:7:8::", "::1:2:3:4:5:6:7:8",
  ]
  for input in bad_v6 {
    let rejected = try {
      ignore(@Net.Ipv6Address::parse(input[:]))
      false
    } catch {
      @Net.NetAddressError::InvalidAddress(..) => true
    }
    assert_true(rejected, msg="expected \{input} to be rejected")
  }
  let bad_v4 = [
    "", "1.2.3", "1.2.3.4.5", "256.0.0.1", "01.2.3.4", "1.2.3.04", "1.2.3.-4", "1..2.3",
    ".1.2.3", "1.2.3.", "0x1.2.3.4", "1.2.3.4 ", "１.2.3.4", "999999999999999.1.1.1",
  ]
  for input in bad_v4 {
    let rejected = try {
      ignore(@Net.Ipv4Address::parse(input[:]))
      false
    } catch {
      @Net.NetAddressError::InvalidAddress(..) => true
    }
    assert_true(rejected, msg="expected \{input} to be rejected")
  }
}

///|
test "Net/deep IPv6: zone ids, scoped literals, and v4-mapped conversion" {
  let scoped = @Net.scoped_ipv6_literal_from_string("FE80::1%en0")
  assert_eq(scoped.zone_id(), Some("en0"))
  assert_eq(scoped.to_string(), "fe80::1%en0")
  assert_eq(scoped.without_zone().to_string(), "fe80::1")
  // zones may not contain '%', '/', brackets, or whitespace
  for
    input in [
      "fe80::1%a%b", "fe80::1%a/b", "fe80::1%a]", "fe80::1%a b", "fe80::1%",
    ] {
    let rejected = try {
      ignore(@Net.scoped_ipv6_literal_from_string(input[:]))
      false
    } catch {
      _ => true
    }
    assert_true(rejected, msg="expected \{input} to be rejected")
  }
  // a scoped literal is required by the scoped parser
  let unscoped = try {
    ignore(@Net.scoped_ipv6_literal_from_string("fe80::1"))
    false
  } catch {
    _ => true
  }
  assert_true(unscoped)
  // numeric zones become scope ids; named zones are not numeric scope ids
  let inet = @Net.InetAddress::make(
    V6(@Net.scoped_ipv6_literal_from_string("fe80::1%7")),
    443,
  )
  assert_eq(inet.to_string(), "[fe80::1%7]:443")
  let named = try {
    ignore(
      @Net.InetAddress::make(
        V6(@Net.scoped_ipv6_literal_from_string("fe80::1%eth0")),
        443,
      ),
    )
    false
  } catch {
    _ => true
  }
  assert_true(named)
  let resolved = @Net.InetAddress::from_host_string("fe80::1%eth0", 80, scope_ids={
    "eth0": 3U,
  })
  assert_eq(resolved.to_string(), "[fe80::1%3]:80")
  // IPv4-mapped conversions
  let mapped = @Net.Ipv6Address::parse("::ffff:192.0.2.1")
  assert_true(mapped.is_ipv4_mapped())
  assert_eq(
    mapped.from_ipv4_mapped(),
    Some(@Net.Ipv4Address::parse("192.0.2.1")),
  )
  assert_eq(
    @Net.IpAddress::V6(mapped).to_canonical(),
    V4(@Net.Ipv4Address::parse("192.0.2.1")),
  )
  assert_eq(@Net.Ipv4Address::parse("192.0.2.1").to_ipv4_mapped(), mapped)
  assert_eq(
    @Net.InetAddress::parse("[::ffff:192.0.2.1]:53").to_canonical().to_string(),
    "192.0.2.1:53",
  )
  // mapped addresses take the IPv4 classification of the embedded address
  assert_false(@Net.Ipv6Address::parse("::ffff:10.0.0.1").is_global())
  assert_true(@Net.Ipv6Address::parse("::ffff:8.8.8.8").is_global())
}

///|
test "Net/deep IPv6: RFC 5952 canonical form properties" {
  let report = @Testing.check(gen_ipv6(), runs=400, seed=0x5952_0001UL, ip => {
    let text = ip.to_string()
    let reparsed = @Net.Ipv6Address::parse(text[:]) catch { _ => return false }
    if reparsed != ip || reparsed.to_string() != text {
      return false
    }
    if ip.is_ipv4_mapped() {
      return text.has_prefix("::ffff:")
    }
    // lowercase, at most one "::", and no group with a leading zero
    if text.to_lower() != text {
      return false
    }
    let first_dc = text.find("::")
    if first_dc is Some(i) && text[i + 1:].find("::") is Some(_) {
      return false
    }
    let groups = text.split(":").filter(g => g.length() > 0).to_array()
    for g in groups {
      if g.length() > 4 || (g.length() > 1 && g.has_prefix("0")) {
        return false
      }
    }
    // "::" must cover the longest zero run, and only runs of two or more groups
    let segs = ip.to_segments()
    let mut best = 0
    let mut run = 0
    for s in segs {
      run = if s == 0 { run + 1 } else { 0 }
      if run > best {
        best = run
      }
    }
    match first_dc {
      None => best < 2
      Some(_) => best >= 2 && groups.length() == 8 - best
    }
  })
  assert_true(report.is_passed())
  // the uncompressed full form parses to the same address
  let full_report = @Testing.check(gen_ipv6(), runs=200, seed=0x5952_0002UL, ip => {
    let full = ip.to_segments().map(s => s.to_string(radix=16)).join(":")
    (@Net.Ipv6Address::parse(full[:]) catch { _ => return false }) == ip
  })
  assert_true(full_report.is_passed())
}

///|
test "Net/deep CIDR: boundary prefixes, host bits, and containment laws" {
  assert_eq(@Net.IpNetwork::from_string("0.0.0.0/0").to_string(), "0.0.0.0/0")
  assert_eq(@Net.IpNetwork::from_string("::/0").to_string(), "::/0")
  assert_eq(
    @Net.IpNetwork::from_string("255.255.255.255/32").to_string(),
    "255.255.255.255/32",
  )
  assert_eq(@Net.IpNetwork::from_string("::1/128").to_string(), "::1/128")
  for
    input in [
      "10.0.0.1/8", "10.0.0.0/33", "10.0.0.0/-1", "10.0.0.0/+8", "10.0.0.0/08", "10.0.0.0/",
      "/8", "10.0.0.0/8/8", "10.0.0.0 /8", "::1/127", "::/129", "fe80::%eth0/64",
      "10.0.0.0/1000000000000",
    ] {
    let rejected = try {
      ignore(@Net.IpNetwork::from_string(input[:]))
      false
    } catch {
      _ => true
    }
    assert_true(rejected, msg="expected \{input} to be rejected")
  }
  // IPv4 networks never contain IPv6 addresses (including mapped ones)
  let v4net = @Net.IpNetwork::from_string("192.0.2.0/24")
  assert_false(v4net.contains(V6(@Net.Ipv6Address::parse("::ffff:192.0.2.1"))))
  // supernet/subnet laws
  let gen = gen_ipv6().zip(@Testing.Gen::int_between(1, 127))
  let report = @Testing.check(gen, runs=200, seed=0xC1D2_0001UL, input => {
    let (ip, prefix) = input
    let net = @Net.Ipv6Network::from_address(ip, prefix) catch {
      _ => return false
    }
    let parent = net.supernet() catch { _ => return false }
    let halves = net.subnets() catch { _ => return false }
    parent.contains_network(net) &&
    net.is_subnet_of(parent) &&
    halves.length() == 2 &&
    halves.all(h => {
      net.contains_network(h) && !h.overlaps(halves[0]) == (h != halves[0])
    }) &&
    halves[0].network_address() == net.network_address() &&
    halves[1].broadcast_address() == net.broadcast_address() &&
    net.contains(ip)
  })
  assert_true(report.is_passed())
}

///|
fn dns_hdr(
  id : Int32,
  flags : Int32,
  qd : Int32,
  an : Int32,
  body : Array[Byte],
) -> Bytes {
  let out : Array[Byte] = []
  for v in [id, flags, qd, an, 0, 0] {
    out.push(((v >> 8) & 0xFF).to_byte())
    out.push((v & 0xFF).to_byte())
  }
  for b in body {
    out.push(b)
  }
  Bytes::from_array(out[:])
}

///|
fn dns_decode_reason(packet : Bytes) -> String {
  try {
    let msg = @Net.DnsMessage::decode(packet[:])
    "ok:\{msg.answers.length()}"
  } catch {
    @Net.DnsError(reason~, ..) => reason.to_string()
  }
}

///|
test "Net/deep DNS wire: name length limits on encode and decode" {
  let l63 = "a".repeat(63)
  // 4 labels -> 63*3 + 61 + 3 dots = 253 octets of text = 255 wire octets
  let max_name = [l63, l63, l63, "b".repeat(61)].join(".")
  let q = @Net.DnsMessage::encode_query(7, max_name[:], A)
  assert_eq(q.length(), 12 + 255 + 4)
  assert_eq(@Net.DnsMessage::decode(q[:]).questions[0].name, max_name)
  // the same name with a trailing dot is identical on the wire
  assert_eq(@Net.DnsMessage::encode_query(7, (max_name + ".")[:], A), q)
  // one more octet exceeds the 255-octet wire limit
  let too_long = try {
    ignore(@Net.DnsMessage::encode_query(7, (max_name + "b")[:], A))
    false
  } catch {
    @Net.DnsError(reason=BadName, ..) => true
    _ => false
  }
  assert_true(too_long)
  // label lengths: 63 fits, 64 does not, empty labels are rejected
  for bad in ["a".repeat(64) + ".com", "a..com", ".com"] {
    let rejected = try {
      ignore(@Net.DnsMessage::encode_query(1, bad[:], A))
      false
    } catch {
      @Net.DnsError(reason=BadName, ..) => true
      _ => false
    }
    assert_true(rejected, msg="expected \{bad} to be rejected")
  }
  // Decoding: a name assembled through compression pointers that exceeds 255
  // wire octets is rejected. Each of 5 labels of 63 bytes points to the next.
  let body : Array[Byte] = []
  for i = 0; i < 5; i = i + 1 {
    body.push(b'\x3F')
    for _j = 0; _j < 63; _j = _j + 1 {
      body.push(b'a')
    }
    let next = 12 + (i + 1) * 66
    body.push((0xC0 | (next >> 8)).to_byte())
    body.push((next & 0xFF).to_byte())
  }
  body.push(b'\x00')
  body.push(b'\x00')
  body.push(b'\x01')
  body.push(b'\x00')
  body.push(b'\x01')
  assert_eq(
    dns_decode_reason(dns_hdr(1, 0x8180, 1, 0, body)),
    "InvalidResponse",
  )
}

///|
test "Net/deep DNS wire: compression pointers, truncation flag, and malformed RRs" {
  // question "a.b" at offset 12, answer owner = pointer to offset 14 ("b"),
  // a forward-looking but valid layout
  let q : Array[Byte] = [
    b'\x01', b'a', b'\x01', b'b', b'\x00', b'\x00', b'\x01', b'\x00', b'\x01',
  ]
  fn answer(
    owner : Array[Byte],
    rtype : Int32,
    rdata : Array[Byte],
  ) -> Array[Byte] {
    let out = owner.copy()
    for v in [rtype, 1] {
      out.push(((v >> 8) & 0xFF).to_byte())
      out.push((v & 0xFF).to_byte())
    }
    for b in [b'\x00', b'\x00', b'\x00', b'\x3C'] {
      out.push(b)
    }
    out.push(((rdata.length() >> 8) & 0xFF).to_byte())
    out.push((rdata.length() & 0xFF).to_byte())
    for b in rdata {
      out.push(b)
    }
    out
  }

  let ptr_b : Array[Byte] = [b'\xC0', b'\x0E']
  let a_ok = q.copy()
  a_ok.append(answer(ptr_b, 1, [b'\xC0', b'\x00', b'\x02', b'\x01']))
  let decoded = @Net.DnsMessage::decode(dns_hdr(9, 0x8180, 1, 1, a_ok)[:])
  assert_eq(decoded.answers, [A(@Net.Ipv4Address::parse("192.0.2.1"))])
  // The TC bit does not affect decoding (the resolver handles fallback)
  let truncated = @Net.DnsMessage::decode(dns_hdr(9, 0x8380, 1, 1, a_ok)[:])
  assert_eq(truncated.answers.length(), 1)
  // CNAME whose RDATA is a pointer chain ending in the question name
  let cname = q.copy()
  cname.append(answer(ptr_b, 5, [b'\x01', b'x', b'\xC0', b'\x0C']))
  assert_eq(
    @Net.DnsMessage::decode(dns_hdr(9, 0x8180, 1, 1, cname)[:]).answers,
    [CNAME(target=@Net.DomainName::from_string("x.a.b"))],
  )
  // Malformed RRs: wrong A/AAAA lengths, RDLENGTH past the end, pointer out of
  // bounds, reserved label type 0x40, truncated RR header, CNAME trailing bytes
  let cases : Array[(String, Array[Byte], Int32)] = [
    ("A len 3", answer(ptr_b, 1, [b'\x01', b'\x02', b'\x03']), 1),
    ("AAAA len 4", answer(ptr_b, 28, [b'\x01', b'\x02', b'\x03', b'\x04']), 1),
    (
      "ptr oob",
      answer([b'\xC0', b'\xFF'], 1, [b'\x01', b'\x02', b'\x03', b'\x04']),
      1,
    ),
    (
      "label 0x40",
      answer([b'\x41', b'a'], 1, [b'\x01', b'\x02', b'\x03', b'\x04']),
      1,
    ),
    ("cname trailing", answer(ptr_b, 5, [b'\xC0', b'\x0C', b'\x00']), 1),
    ("mx short", answer(ptr_b, 15, [b'\x00', b'\x0A']), 1),
    ("srv short", answer(ptr_b, 33, [b'\x00']), 1),
    ("txt overrun", answer(ptr_b, 16, [b'\x05', b'a']), 1),
    ("caa tag overrun", answer(ptr_b, 257, [b'\x00', b'\x09', b'i']), 1),
    ("soa short", answer(ptr_b, 6, [b'\x00', b'\x00', b'\x00']), 1),
    ("header only", [b'\xC0', b'\x0E', b'\x00', b'\x01'], 1),
    (
      "ancount too high",
      answer(ptr_b, 1, [b'\x01', b'\x02', b'\x03', b'\x04']),
      2,
    ),
  ]
  for c in cases {
    let (label, rr, ancount) = c
    let pkt = q.copy()
    pkt.append(rr)
    assert_eq(
      dns_decode_reason(dns_hdr(9, 0x8180, 1, ancount, pkt)),
      "InvalidResponse",
      msg=label,
    )
  }
  // Unknown RR types are skipped rather than rejected
  let unknown = q.copy()
  unknown.append(answer(ptr_b, 99, [b'\x01']))
  assert_eq(dns_decode_reason(dns_hdr(9, 0x8180, 1, 1, unknown)), "ok:0")
}

///|
test "Net/deep DNS wire: decode never aborts on mutated valid responses" {
  let msg : @Net.DnsMessage = {
    id: 0x4242,
    is_response: true,
    rcode: 0,
    recursion_desired: true,
    recursion_available: true,
    questions: [{ name: "svc.example.test", record_type: SRV, }],
    answers: [
      SRV(
        priority=1,
        weight=2,
        port=443,
        target=@Net.DomainName::from_string("host.example.test"),
      ),
      TXT(chunks=["hello", "wörld"]),
      CAA(critical=true, tag="issue", value="ca.example"),
    ],
  }
  let wire = msg.encode_response()
  assert_eq(@Net.DnsMessage::decode(wire[:]), msg)
  let gen = @Testing.Gen::int_between(0, wire.length() - 1)
    .zip(@Testing.Gen::int_between(0, 255))
    .zip(@Testing.Gen::int_between(0, wire.length()))
  let report = @Testing.check(gen, runs=500, seed=0xD0D0_0001UL, input => {
    let ((pos, value), cut) = input
    let mutated = Bytes::makei(cut, i => {
      if i == pos {
        value.to_byte()
      } else {
        wire[i]
      }
    })
    try {
      ignore(@Net.DnsMessage::decode(mutated[:]))
      true
    } catch {
      @Net.DnsError(..) => true
    }
  })
  assert_true(report.is_passed())
}

///|
async test "Net/deep WebSocketConn::connect rejects malformed URLs on every target" {
  for
    url in [
      "", "localhost:80", "http://127.0.0.1/", "ftp://x/", "ws://", "wss:///path",
      "ws:/x",
    ] {
    let out = @Net.WebSocketConn::connect(url)
    assert_true(
      out is Failure(OpenError(_)),
      msg="expected OpenError for \{url}",
    )
  }
  let neg = @Net.WebSocketConn::connect(
    "ws://127.0.0.1:1/",
    options=@Net.WebSocketOptions::new(max_message_size=Some(-1)),
  )
  assert_true(neg is Failure(OpenError(_)))
}

///|
async test "Net/deep WebSocketConn::pair ping limits and close handshake codes" {
  let (a, b) = @Net.WebSocketConn::pair()
  // control frame payloads are limited to 125 bytes (RFC 6455 5.5)
  assert_true(a.ping(payload=Bytes::make(125, b'p')[:]) is Success(_))
  assert_true(
    a.ping(payload=Bytes::make(126, b'p')[:]) is Failure(WriteError(_)),
  )
  // invalid close codes and over-long reasons are refused and leave it open
  for code in [999, 1004, 1005, 1006, 1015, 1016, 2999, 5000] {
    assert_true(
      a.send_close(code~) is Failure(WriteError(_)),
      msg="code \{code}",
    )
  }
  assert_true(a.send_close(reason="r".repeat(124)) is Failure(WriteError(_)))
  assert_false(a.is_closed())
  // buffered messages are delivered before the close code
  deep_ok(a.send_text("last words"))
  deep_ok(a.send_close(code=4001, reason="bye"))
  assert_true(a.is_closed())
  assert_true(a.send_text("late") is Failure(WriteError(_)))
  assert_true(a.send_close() is Failure(WriteError(_)))
  assert_eq(deep_ok(b.recv()), Some(Text("last words")))
  assert_true(b.recv() is Failure(CloseError(code=4001, reason="bye")))
  // 1000 is a clean close: the peer sees end-of-stream
  let (c, d) = @Net.WebSocketConn::pair()
  deep_ok(c.send_bytes(b"\x01"[:]))
  deep_ok(c.send_close(code=1000))
  assert_eq(deep_ok(d.recv()), Some(Binary(b"\x01")))
  assert_eq(deep_ok(d.recv()), None)
  // to_socket().end() is a graceful close
  let (e, f) = @Net.WebSocketConn::pair()
  let sock = e.to_socket()
  deep_ok(sock.write(b"z"))
  deep_ok(sock.end())
  assert_true(e.is_closed())
  assert_eq(deep_ok(f.recv()), Some(Binary(b"z")))
  assert_eq(deep_ok(f.recv()), None)
}

///|
async test "Net/deep Socket::pair backpressure, half-close, and write cancellation" {
  // buffer_size=1: the second write suspends until the reader drains a chunk
  let (a, b) = @Net.Socket::pair(buffer_size=1)
  let written : Ref[Int32] = { val: 0, }
  @async.with_task_group(tg => {
    tg.spawn_bg(() => {
      for i = 0; i < 3; i = i + 1 {
        ignore(deep_ok(a.write(Bytes::make(1, i.to_byte()))))
        written.val = written.val + 1
      }
    })
    @async.pause()
    @async.pause()
    assert_eq(written.val, 1)
    assert_eq(deep_ok(b.read()), Some(b"\x00"))
    @async.pause()
    @async.pause()
    assert_eq(written.val, 2)
    assert_eq(deep_ok(b.read()), Some(b"\x01"))
    assert_eq(deep_ok(b.read()), Some(b"\x02"))
  })
  assert_eq(written.val, 3)
  // half-close: a.end() lets b drain and see EOF while b can still write back
  deep_ok(a.write(b"tail"))
  deep_ok(a.end())
  assert_true(a.write(b"after end") is Failure(WriteError(_)))
  assert_eq(deep_ok(b.read()), Some(b"tail"))
  assert_eq(deep_ok(b.read()), None)
  deep_ok(b.write(b"reply"))
  assert_eq(deep_ok(a.read()), Some(b"reply"))
  // a write blocked on a full buffer reports Interrupted when cancelled
  let (c, _d) = @Net.Socket::pair(buffer_size=1)
  deep_ok(c.write(b"fill"))
  let blocked : Ref[@Concurrent.Outcome[Unit, @Net.SocketError]?] = {
    val: None,
  }
  @async.with_task_group(tg => {
    let task = tg.spawn(() => blocked.val = Some(c.write(b"blocked")))
    @async.pause()
    task.cancel()
  })
  assert_true(blocked.val is Some(Interrupted(_)))
  // closing one side ends the peer's reads and fails its writes
  let (e, f) = @Net.Socket::pair()
  e.close()
  assert_eq(deep_ok(f.read()), None)
  assert_true(f.write(b"x") is Failure(WriteError(_)))
  assert_eq(deep_ok(e.read()), None)
}

///|
async test "Net/deep Socket::read_string reassembles UTF-8 split at any byte boundary" {
  let gen_char = @Testing.Gen::frequency(
    [
      (3, @Testing.Gen::char_range(0x20, 0x7E)),
      (2, @Testing.Gen::char_range(0xA0, 0x7FF)),
      (2, @Testing.Gen::char_range(0x800, 0xD7FF)),
      (1, @Testing.Gen::char_range(0x10000, 0x10FFFF)),
    ][:],
  )
  let gen = @Testing.Gen::string_of(gen_char, max_len=24).zip(
    @Testing.Gen::array_of(@Testing.Gen::int_between(1, 5), max_len=12),
  )
  let report = @Testing.check_async(gen, runs=120, seed=0x0F7F_8001UL, async fn(
    input,
    _h,
  ) {
    let (text, cuts) = input
    let bytes = @utf8.encode(text[:])
    let (w, r) = @Net.Socket::pair(buffer_size=256)
    let mut pos = 0
    let mut k = 0
    while pos < bytes.length() {
      let step = if cuts.is_empty() { 1 } else { cuts[k % cuts.length()] }
      let end = if pos + step > bytes.length() {
        bytes.length()
      } else {
        pos + step
      }
      ignore(w.write(bytes[pos:end].to_owned()))
      pos = end
      k = k + 1
    }
    ignore(w.end())
    let sb = StringBuilder()
    while true {
      match r.read_string() {
        Success(Some(s)) => sb.write_string(s)
        Success(None) => break
        _ => return (Success(false) : @Concurrent.Outcome[Bool, String])
      }
    }
    (Success(sb.to_string() == text) : @Concurrent.Outcome[Bool, String])
  })
  assert_true(report.is_passed())
}

///|
async test "Net/deep DatagramSocket backing socket is released when its scope is already closed" {
  let closes : Ref[Int32] = { val: 0, }
  let scope = @Async.AsyncScope::new()
  ignore(scope.close_sequential(Succeeded, 1000))
  let backing = @Net.BackingDatagramSocket::make(
    local_address=@Net.InetAddress::parse("127.0.0.1:9"),
    send=(_payload, _target) => Success(()),
    receive=_max => Failure(DatagramReadError("unused")),
    close=() => closes.val = closes.val + 1,
  )
  let sock = @Net.DatagramSocket::make_from_backing_socket(backing, scope~)
  assert_true(sock.is_closed())
  assert_eq(closes.val, 1)
  sock.close()
  assert_eq(closes.val, 1)
  assert_true(
    sock.send(b"x", @Net.InetAddress::parse("127.0.0.1:9"))
    is Failure(DatagramClosedError(_)),
  )
  // an open scope closes the socket exactly once when the scope closes
  let live_scope = @Async.AsyncScope::new()
  let sock2 = @Net.DatagramSocket::make_from_backing_socket(
    backing,
    scope=live_scope,
  )
  assert_false(sock2.is_closed())
  ignore(live_scope.close_sequential(Succeeded, 1000))
  assert_true(sock2.is_closed())
  assert_eq(closes.val, 2)
  // loopback pair: wrong target, truncation, and peer close
  let (x, y) = @Net.DatagramSocket::pair()
  assert_true(
    x.send(b"hi", @Net.InetAddress::parse("127.0.0.1:1"))
    is Failure(DatagramWriteError(_)),
  )
  deep_ok(x.send(b"abcdef", y.local_address()))
  let pkt = deep_ok(y.receive(max_len=3))
  assert_eq(pkt.payload, b"abc")
  assert_eq(pkt.address, x.local_address())
  x.close()
  assert_true(y.receive() is Failure(DatagramClosedError(_)))
}

///|
test "Net/deep IDNA: shared UTS #46 mapping, NFC, CONTEXTJ and Bidi" {
  // NFC after mapping: a decomposed accent equals the precomposed one
  assert_eq(domain_or_err("cafe\u{301}.fr"), "xn--caf-dma.fr")
  assert_eq(domain_or_err("café.fr"), "xn--caf-dma.fr")
  // full UTS #46 mapping (compatibility forms, ignored code points)
  assert_eq(domain_or_err("Ⅻ.com"), "xii.com")
  assert_eq(domain_or_err("a\u{AD}b.com"), "ab.com")
  assert_eq(domain_or_err("ǅ.com"), "xn--d-toa.com")
  // ZWJ after a virama is allowed (CONTEXTJ); elsewhere it is not
  assert_eq(domain_or_err("a\u{94D}\u{200D}b.in"), "xn--ab-fsf014u.in")
  assert_eq(domain_or_err("a\u{200D}b.com"), "<invalid>")
  // disallowed code points and a leading combining mark
  assert_eq(domain_or_err("\u{E000}.com"), "<invalid>")
  assert_eq(domain_or_err("\u{301}a.com"), "<invalid>")
  // CheckBidi: every label of a Bidi domain must satisfy the Bidi Rule
  assert_eq(domain_or_err("עברית.il"), "xn--5dbqzzl.il")
  assert_eq(domain_or_err("1a.\u{5D0}"), "<invalid>")
  // a pre-encoded label that decodes to a non-NFC label is rejected
  let not_nfc = @Data.punycode_encode("e\u{301}").unwrap()
  assert_eq(domain_or_err("xn--\{not_nfc}.com"), "<invalid>")
  // hyphen rules apply to the Unicode form of A-labels
  assert_eq(domain_or_err("-ü.com"), "<invalid>")
  assert_eq(domain_or_err("ü-.com"), "<invalid>")
  assert_eq(domain_or_err("üü--x.com"), "<invalid>")
  // ASCII labels keep "--" in positions 3-4
  assert_eq(domain_or_err("r3---sn-abc.example"), "r3---sn-abc.example")
  // oversized inputs are rejected before encoding
  assert_eq(domain_or_err("ü".repeat(2000) + ".com"), "<invalid>")
}
