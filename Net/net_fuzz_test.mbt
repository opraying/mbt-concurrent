///|
fn gen_label() -> @Testing.Gen[String] {
  let alnum = @Testing.Gen::one_of(
    [
      'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'k', 'm', 'n', 'p', 'r', 's', 't',
      'x', 'z', '0', '1', '2', '9',
    ][:],
  )
  let first = @Testing.Gen::one_of(
    ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'm', 'n', 's', 't', 'x', 'z'][:],
  )
  first
  .zip(@Testing.Gen::string_of(alnum, max_len=10))
  .map(pair => {
    let (ch, rest) = pair
    let sb = StringBuilder()
    sb.write_char(ch)
    sb.write_string(rest)
    sb.to_string()
  })
}

///|
fn gen_domain_string() -> @Testing.Gen[String] {
  let tld = @Testing.Gen::one_of(["com", "net", "org", "io", "dev", "test"][:])
  gen_label()
  .zip3(gen_label(), tld)
  .map(t => {
    let (a, b, c) = t
    "\{a}.\{b}.\{c}"
  })
}

///|
fn gen_ipv4() -> @Testing.Gen[@Net.Ipv4Address] {
  let oct = @Testing.Gen::int_between(0, 255)
  oct
  .zip(oct)
  .zip(oct.zip(oct))
  .map(quad => {
    let ((a, b), (c, d)) = quad
    @Net.Ipv4Address::from_u32(
      (a.reinterpret_as_uint() << 24) |
      (b.reinterpret_as_uint() << 16) |
      (c.reinterpret_as_uint() << 8) |
      d.reinterpret_as_uint(),
    )
  })
}

///|
fn gen_ipv6() -> @Testing.Gen[@Net.Ipv6Address] {
  // Mix zeros and arbitrary 16-bit segments to heavily exercise RFC 5952 compression
  let seg = @Testing.Gen::frequency(
    [(3, @Testing.Gen::constant(0)), (5, @Testing.Gen::int_between(1, 0xFFFF))][:],
  )
  seg
  .zip(seg)
  .zip(seg.zip(seg))
  .zip(seg.zip(seg).zip(seg.zip(seg)))
  .map(octs => {
    let (((s0, s1), (s2, s3)), ((s4, s5), (s6, s7))) = octs
    let hi = (s0.to_uint64() << 48) |
      (s1.to_uint64() << 32) |
      (s2.to_uint64() << 16) |
      s3.to_uint64()
    let lo = (s4.to_uint64() << 48) |
      (s5.to_uint64() << 32) |
      (s6.to_uint64() << 16) |
      s7.to_uint64()
    @Net.Ipv6Address::from_u64(hi, lo)
  })
}

///|
fn gen_dns_record() -> @Testing.Gen[@Net.DnsRecord] {
  let gen_a = gen_ipv4().map(ip => @Net.DnsRecord::A(ip))
  let gen_aaaa = gen_ipv6().map(ip => @Net.DnsRecord::AAAA(ip))
  let gen_cname = gen_domain_string().map(s => {
    @Net.DnsRecord::CNAME(target=@Net.domain_name_from_input_unsafe(Text(s)))
  })
  let gen_ns = gen_domain_string().map(s => {
    @Net.DnsRecord::NS(host=@Net.domain_name_from_input_unsafe(Text(s)))
  })
  let gen_ptr = gen_domain_string().map(s => @Net.DnsRecord::PTR(host=s))
  let gen_mx = @Testing.Gen::int_between(0, 65535)
    .zip(gen_domain_string())
    .map(p => {
      let (priority, ex) = p
      @Net.DnsRecord::MX(
        priority~,
        exchange=@Net.domain_name_from_input_unsafe(Text(ex)),
      )
    })
  let gen_txt = @Testing.Gen::non_empty_array_of(
    @Testing.Gen::ascii_string(max_len=24),
    max_len=4,
  ).map(chunks => @Net.DnsRecord::TXT(chunks~))
  let gen_srv = @Testing.Gen::int_between(0, 65535)
    .zip3(
      @Testing.Gen::int_between(0, 65535),
      @Testing.Gen::int_between(0, 65535),
    )
    .zip(gen_domain_string())
    .map(p => {
      let ((priority, weight, port), target) = p
      @Net.DnsRecord::SRV(
        priority~,
        weight~,
        port~,
        target=@Net.domain_name_from_input_unsafe(Text(target)),
      )
    })
  let gen_soa = gen_domain_string()
    .zip(gen_domain_string())
    .zip(@Testing.Gen::int_between(1, 1000000))
    .map(p => {
      let ((primary, admin), ser) = p
      @Net.DnsRecord::SOA(
        primary=@Net.domain_name_from_input_unsafe(Text(primary)),
        admin=@Net.domain_name_from_input_unsafe(Text(admin)),
        serial=ser.reinterpret_as_uint(),
        refresh=@Concurrent.Duration::seconds(3600L),
        retry=@Concurrent.Duration::seconds(600L),
        expire=@Concurrent.Duration::seconds(86400L),
        minimum=@Concurrent.Duration::seconds(300L),
      )
    })
  let gen_caa = @Testing.Gen::bool()
    .zip(@Testing.Gen::one_of(["issue", "issuewild", "iodef"][:]))
    .zip(@Testing.Gen::ascii_string(max_len=24))
    .map(p => {
      let ((critical, tag), value) = p
      @Net.DnsRecord::CAA(critical~, tag~, value~)
    })
  @Testing.Gen::choice_gen(
    [
      gen_a, gen_aaaa, gen_cname, gen_ns, gen_ptr, gen_mx, gen_txt, gen_srv, gen_soa,
      gen_caa,
    ][:],
  )
}

///|
test "Net/fuzz: DnsMessage encode_query & encode_response roundtrip (240 runs)" {
  let gen_rtype = @Testing.Gen::one_of(@Net.DnsRecordType::all()[:])
  let gen_query = @Testing.Gen::int_between(0, 65535)
    .zip3(gen_domain_string(), gen_rtype)
    .zip(@Testing.Gen::bool())

  let q_report = @Testing.check(gen_query, runs=240, seed=0xD15_0001UL, input => {
    let ((id_int, name, rtype), rd) = input
    let id = id_int.to_uint16()
    try {
      let wire = @Net.DnsMessage::encode_query(
        id,
        name[:],
        rtype,
        recursion_desired=rd,
      )
      let decoded = @Net.DnsMessage::decode(wire[:])
      decoded.id == id &&
      !decoded.is_response &&
      decoded.rcode == 0 &&
      decoded.recursion_desired == rd &&
      decoded.questions == [{ name, record_type: rtype, }] &&
      decoded.answers.length() == 0
    } catch {
      _ => false
    }
  })
  assert_true(q_report.is_passed())

  let gen_resp = @Testing.Gen::int_between(0, 65535)
    .zip(gen_domain_string())
    .zip(@Testing.Gen::array_of(gen_dns_record(), max_len=5))
    .zip(@Testing.Gen::int_between(0, 5))

  let r_report = @Testing.check(gen_resp, runs=240, seed=0xD15_0002UL, input => {
    let (((id_int, qname), answers), rcode) = input
    let qtype : @Net.DnsRecordType = if answers.length() > 0 {
      answers[0].record_type()
    } else {
      A
    }
    let msg : @Net.DnsMessage = {
      id: id_int.to_uint16(),
      is_response: true,
      rcode,
      recursion_desired: true,
      recursion_available: true,
      questions: [{ name: qname, record_type: qtype, }],
      answers,
    }
    try {
      let wire = msg.encode_response()
      let decoded = @Net.DnsMessage::decode(wire[:])
      decoded == msg
    } catch {
      _ => false
    }
  })
  assert_true(r_report.is_passed())
}

///|
test "Net/fuzz: DnsMessage::decode malformed bytes & cyclic compression pointer guards (300+ runs)" {
  // 1. Explicit self-loop compression pointer at offset 12: 0xC0 0x0C
  let self_loop = Bytes::from_array([
    b'\x12', b'\x34', // ID
     b'\x81', b'\x80', // Flags
     b'\x00', b'\x01', // QDCOUNT = 1
     b'\x00', b'\x00', // ANCOUNT = 0
     b'\x00', b'\x00', // NSCOUNT = 0
     b'\x00', b'\x00', // ARCOUNT = 0
     b'\xC0', b'\x0C', // Pointer to offset 12 (self!)
     b'\x00', b'\x01', // QTYPE A
     b'\x00', b'\x01', // QCLASS IN
  ])
  let self_loop_err = try {
    ignore(@Net.DnsMessage::decode(self_loop[:]))
    false
  } catch {
    @Net.DnsError(reason=InvalidResponse, ..) => true
    _ => false
  }
  assert_true(self_loop_err)

  // 2. Explicit 2-node mutual pointer cycle: offset 12 -> 14, offset 14 -> 12
  let two_cycle = Bytes::from_array([
    b'\xAB', b'\xCD', // ID
     b'\x81', b'\x80', // Flags
     b'\x00', b'\x01', // QDCOUNT = 1
     b'\x00', b'\x00', // ANCOUNT = 0
     b'\x00', b'\x00', // NSCOUNT = 0
     b'\x00', b'\x00', // ARCOUNT = 0
     b'\xC0', b'\x0E', // Offset 12 -> points to offset 14
     b'\xC0', b'\x0C', // Offset 14 -> points back to offset 12
     b'\x00', b'\x01', b'\x00', b'\x01',
  ])
  let two_cycle_err = try {
    ignore(@Net.DnsMessage::decode(two_cycle[:]))
    false
  } catch {
    @Net.DnsError(reason=InvalidResponse, ..) => true
    _ => false
  }
  assert_true(two_cycle_err)

  // 3. Truncated headers (0..11 bytes) must cleanly raise InvalidResponse
  for len = 0; len < 12; len = len + 1 {
    let short_pkt = Bytes::make(len, b'\x00')
    let raised = try {
      ignore(@Net.DnsMessage::decode(short_pkt[:]))
      false
    } catch {
      @Net.DnsError(reason=InvalidResponse, ..) => true
      _ => false
    }
    assert_true(raised)
  }

  // 4. Huge RDLENGTH exceeding packet bounds must cleanly raise InvalidResponse
  let huge_rdlen = Bytes::from_array([
    b'\x00', b'\x01', // ID
     b'\x81', b'\x80', // Flags
     b'\x00', b'\x00', // QDCOUNT = 0
     b'\x00', b'\x01', // ANCOUNT = 1
     b'\x00', b'\x00', // NSCOUNT
     b'\x00', b'\x00', // ARCOUNT
     b'\x00', // owner = "."
     b'\x00', b'\x01', // TYPE A
     b'\x00', b'\x01', // CLASS IN
     b'\x00', b'\x00', b'\x00', b'\x3C', // TTL
     b'\xFF', b'\xFF', // RDLENGTH = 65535 (huge!)
     b'\x7F', b'\x00', b'\x00', b'\x01',
  ])
  let huge_rdlen_err = try {
    ignore(@Net.DnsMessage::decode(huge_rdlen[:]))
    false
  } catch {
    @Net.DnsError(reason=InvalidResponse, ..) => true
    _ => false
  }
  assert_true(huge_rdlen_err)

  // 5. Fuzz 300 arbitrary byte arrays biased toward header + pointer bytes (0xC0..0xFF)
  let gen_byte = @Testing.Gen::frequency(
    [
      (3, @Testing.Gen::int_between(0, 255)),
      (2, @Testing.Gen::int_between(0xC0, 0xFF)),
      (2, @Testing.Gen::int_between(0, 24)),
    ][:],
  ).map(n => n.to_byte())
  let gen_packet = @Testing.Gen::array_of(gen_byte, max_len=128)

  let fuzz_report = @Testing.check(gen_packet, runs=300, seed=0xBAD_D15UL, arr => {
    let pkt = Bytes::from_array(arr[:])
    // Must never panic or infinite-loop: either decodes cleanly or raises DnsError
    try {
      let _ = @Net.DnsMessage::decode(pkt[:])
      true
    } catch {
      @Net.DnsError(..) => true
    }
  })
  assert_true(fuzz_report.is_passed())
}

///|
test "Net/fuzz: Ipv4Address, Ipv6Address, IpNetwork containment, & Host/DomainName/Punycode (240 runs each)" {
  // 1. Ipv4Address roundtrips + IpNetwork V4 containment invariants
  let gen_v4_net = gen_ipv4().zip(@Testing.Gen::int_between(0, 32))
  let v4_report = @Testing.check(gen_v4_net, runs=240, seed=0x404_0001UL, input => {
    let (ip, prefix) = input
    try {
      let parsed = @Net.Ipv4Address::parse(ip.to_string()[:])
      let from_b = @Net.Ipv4Address::from_bytes(ip.to_bytes()[:])
      let from_u = @Net.Ipv4Address::from_u32(ip.to_u32())
      if parsed != ip || from_b != ip || from_u != ip {
        return false
      }
      let net = @Net.IpNetwork::from_address(V4(ip), prefix)
      let ok_contains = net.contains(V4(ip)) &&
        net.contains(net.network_address()) &&
        net.contains(net.broadcast_address()) &&
        net.contains_network(net) &&
        net.overlaps(net)
      if !ok_contains {
        return false
      }
      if prefix > 0 {
        let sup = net.supernet()
        if !sup.contains(V4(ip)) ||
          !net.is_subnet_of(sup) ||
          !sup.is_supernet_of(net) {
          return false
        }
      }
      if prefix < 32 {
        let subs = net.subnets()
        if subs.length() != 2 {
          return false
        }
        let in_either = subs[0].contains(V4(ip)) || subs[1].contains(V4(ip))
        if !in_either ||
          !subs[0].is_subnet_of(net) ||
          !subs[1].is_subnet_of(net) {
          return false
        }
      }
      true
    } catch {
      _ => false
    }
  })
  assert_true(v4_report.is_passed())

  // 2. Ipv6Address roundtrips + IpNetwork V6 containment invariants
  let gen_v6_net = gen_ipv6().zip(@Testing.Gen::int_between(0, 128))
  let v6_report = @Testing.check(gen_v6_net, runs=240, seed=0x606_0002UL, input => {
    let (ip, prefix) = input
    try {
      let parsed = @Net.Ipv6Address::parse(ip.to_string()[:])
      let from_b = @Net.Ipv6Address::from_bytes(ip.to_bytes()[:])
      if parsed != ip || from_b != ip {
        return false
      }
      let net = @Net.IpNetwork::from_address(V6(ip), prefix)
      let ok_contains = net.contains(V6(ip)) &&
        net.contains(net.network_address()) &&
        net.contains(net.broadcast_address()) &&
        net.contains_network(net) &&
        net.overlaps(net)
      if !ok_contains {
        return false
      }
      if prefix > 0 {
        let sup = net.supernet()
        if !sup.contains(V6(ip)) || !net.is_subnet_of(sup) {
          return false
        }
      }
      true
    } catch {
      _ => false
    }
  })
  assert_true(v6_report.is_passed())

  // 3. Host, DomainName, and Punycode (IDNA) idempotence
  let uni_prefix = @Testing.Gen::one_of(
    [
      "münchen", "bücher", "café", "naïve", "東京", "пример", "αβγ",
      "api",
    ][:],
  )
  let gen_idn = uni_prefix
    .zip(gen_label())
    .map(p => {
      let (u, l) = p
      "\{u}.\{l}.example"
    })
  let idn_report = @Testing.check(gen_idn, runs=240, seed=0x1D4_0003UL, raw_name => {
    try {
      let d1 = @Net.DomainName::from_string(raw_name[:])
      let d2 = @Net.DomainName::from_string(d1.to_string()[:])
      let host = @Net.Host::from_string(raw_name[:])
      let host_rt = @Net.Host::from_string(host.to_string()[:])
      d1 == d2 && host == @Net.Host::Domain(d1) && host_rt == host
    } catch {
      _ => false
    }
  })
  assert_true(idn_report.is_passed())
}

///|
async test "Net/fuzz: WebSocketConn::pair & to_socket() bidirectional framing on all targets" {
  let gen_frames = @Testing.Gen::array_of(
    @Testing.Gen::choice_gen(
      [
        @Testing.Gen::ascii_string(max_len=32).map(s => {
          @Net.WebSocketMessage::Text(s)
        }),
        @Testing.Gen::array_of(
          @Testing.Gen::int_between(0, 255).map(n => n.to_byte()),
          max_len=32,
        ).map(bs => @Net.WebSocketMessage::Binary(Bytes::from_array(bs[:]))),
      ][:],
    ),
    max_len=12,
  )

  let report : @Testing.CheckReport[Array[@Net.WebSocketMessage]] = @Testing.check_async(
    gen_frames,
    runs=80,
    seed=0x50C_0004UL,
    async fn(frames, _harness) -> @Concurrent.Outcome[Bool, String] {
      // 1. Direct WebSocketConn::pair roundtrip
      let (a, b) = @Net.WebSocketConn::pair(capacity=32)
      let _ = match a.ping(payload=b"p"[:]) {
        Success(_) => ()
        _ => return Success(false)
      }
      for frame in frames {
        let sent = match frame {
          Text(s) => a.send_text(s[:])
          Binary(bs) => a.send_bytes(bs[:])
        }
        guard sent is Success(_) else { return Success(false) }
      }
      a.close()
      let received : Array[@Net.WebSocketMessage] = []
      while true {
        match b.recv() {
          Success(Some(m)) => received.push(m)
          Success(None) => break
          _ => return Success(false)
        }
      }
      b.close()
      if received != frames {
        return Success(false)
      }

      // 2. WebSocketConn::to_socket() adapter decodes Text as UTF-8 and passes Binary directly
      let (ws_in, ws_out) = @Net.WebSocketConn::pair(capacity=32)
      let sock_out = ws_out.to_socket()
      let sock_in = ws_in.to_socket()
      for frame in frames {
        let sent = match frame {
          Text(s) => ws_in.send_text(s[:])
          Binary(bs) => ws_in.send_bytes(bs[:])
        }
        guard sent is Success(_) else { return Success(false) }
      }
      // Also write back via sock_out -> read via sock_in
      guard sock_out.write(b"ack-frame") is Success(_) else {
        return Success(false)
      }
      ws_in.close()
      for frame in frames {
        let expected_bytes = match frame {
          Text(s) => @utf8.encode(s[:])
          Binary(bs) => bs
        }
        match sock_out.read() {
          Success(Some(got)) =>
            if got != expected_bytes {
              return Success(false)
            }
          _ => return Success(false)
        }
      }
      match sock_out.read() {
        Success(None) => ()
        _ => return Success(false)
      }
      sock_out.close()
      sock_in.close()
      Success(true)
    },
  )
  assert_true(report.is_passed())
}
