///|
fn[A, E] expect_ok_net(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
test "Net/Ipv4Address parse, format, bytes, octets, and predicates" {
  let lo = @Net.Ipv4Address::loopback()
  assert_eq(lo.to_string(), "127.0.0.1")
  assert_true(lo.is_loopback())
  assert_true(lo.is_unicast())
  assert_false(lo.is_global())
  assert_eq(lo.octets(), (b'\x7f', b'\x00', b'\x00', b'\x01'))
  assert_eq(@Net.Ipv4Address::from_bytes(lo.to_bytes()[:]), lo)

  let parsed = @Net.Ipv4Address::parse("192.168.1.42")
  assert_eq(parsed.to_string(), "192.168.1.42")
  assert_true(parsed.is_private())
  assert_false(parsed.is_global())
  assert_eq(@Net.ipv4_from_octets(192, 168, 1, 42), parsed)

  assert_true(@Net.ipv4_from_string("10.0.0.1").is_private())
  assert_true(@Net.ipv4_from_string("172.16.5.1").is_private())
  assert_true(@Net.ipv4_from_string("169.254.10.20").is_link_local())
  assert_true(@Net.ipv4_from_string("224.0.0.251").is_multicast())
  assert_true(@Net.ipv4_from_string("100.64.0.1").is_cgnat())
  assert_true(@Net.ipv4_from_string("192.0.2.1").is_documentation())
  assert_true(@Net.ipv4_from_string("198.51.100.7").is_documentation())
  assert_true(@Net.ipv4_from_string("203.0.113.9").is_documentation())
  assert_true(@Net.ipv4_unspecified().is_unspecified())
  assert_true(@Net.ipv4_broadcast().is_broadcast())
  assert_false(@Net.ipv4_broadcast().is_multicast())
  assert_false(@Net.ipv4_broadcast().is_unicast())

  let pub_ip = @Net.ipv4_from_string("8.8.8.8")
  assert_true(pub_ip.is_global())
  assert_true(pub_ip.is_unicast())

  // Reject malformed IPv4 literals
  let bad_inputs : Array[String] = [
    "", "01.2.3.4", "256.0.0.1", "1.2.3", "1.2.3.4.5", "1.2.3.-1", "a.b.c.d",
  ]
  for bad in bad_inputs {
    let ok = try {
      let _ = @Net.Ipv4Address::parse(bad[:])
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }
}

///|
test "Net/Ipv6Address RFC 5952 compression, zone id, IPv4-mapped, and predicates" {
  // RFC 5952 longest zero run & first-wins tie break
  assert_eq(
    @Net.Ipv6Address::parse("2001:0db8:0000:0000:0001:0000:0000:0001").to_string(),
    "2001:db8::1:0:0:1",
  )
  assert_eq(
    @Net.Ipv6Address::parse("2001:db8:0:0:1:0:0:0").to_string(),
    "2001:db8:0:0:1::",
  )
  // Single zero group must NOT be compressed per RFC 5952
  assert_eq(
    @Net.Ipv6Address::parse("2001:db8:0:1:1:1:1:1").to_string(),
    "2001:db8:0:1:1:1:1:1",
  )
  assert_eq(@Net.Ipv6Address::unspecified().to_string(), "::")
  assert_eq(@Net.Ipv6Address::loopback().to_string(), "::1")

  // Zone id preservation on scoped IPv6 literal (plain Ipv6Address::parse rejects %zone)
  let ll = @Net.scoped_ipv6_literal_from_string("fe80::1%eth0")
  assert_eq(ll.zone_id(), Some("eth0"))
  assert_eq(ll.to_string(), "fe80::1%eth0")
  assert_true(ll.is_link_local())
  assert_false(ll.is_global())
  assert_eq(ll.without_zone().to_string(), "fe80::1")

  // IPv4-mapped ::ffff:a.b.c.d
  let mapped = @Net.Ipv4Address::parse("192.0.2.1").to_ipv4_mapped()
  assert_true(mapped.is_ipv4_mapped())
  assert_eq(mapped.to_string(), "::ffff:192.0.2.1")
  assert_eq(@Net.Ipv6Address::parse("::ffff:192.0.2.1"), mapped)
  assert_eq(
    mapped.from_ipv4_mapped(),
    Some(@Net.Ipv4Address::parse("192.0.2.1")),
  )
  assert_eq(
    @Net.IpAddress::V6(mapped).to_canonical(),
    @Net.IpAddress::V4(@Net.Ipv4Address::parse("192.0.2.1")),
  )

  // Predicates & bytes roundtrip
  let ula = @Net.Ipv6Address::parse("fd12:3456:789a::1")
  assert_true(ula.is_unique_local())
  assert_false(ula.is_global())
  let mcast = @Net.Ipv6Address::parse("ff02::1")
  assert_true(mcast.is_multicast())
  assert_false(mcast.is_unicast())
  let global6 = @Net.Ipv6Address::parse("2606:4700:4700::1111")
  assert_true(global6.is_global())
  assert_eq(@Net.Ipv6Address::from_bytes(global6.to_bytes()[:]), global6)
  assert_eq(global6.to_octets().length(), 16)
  assert_eq(global6.to_segments().length(), 8)

  // IpAddress helpers
  let v4_ip = @Net.ip_from_string("127.0.0.1")
  let v6_ip = @Net.ip_from_string("::1")
  assert_eq(@Net.width(v4_ip), 32)
  assert_eq(@Net.width(v6_ip), 128)
  assert_eq(@Net.family_of(v4_ip), @Net.IpFamily::IPv4)
  assert_eq(@Net.family_of(v6_ip), @Net.IpFamily::IPv6)
  assert_true(@Net.compare_ip(v4_ip, v6_ip) < 0)
  assert_true(@Net.equals_ip(v4_ip, @Net.from_bytes(@Net.to_bytes(v4_ip)[:])))
  assert_true(@Net.equals_ip(v6_ip, @Net.from_bytes(@Net.to_bytes(v6_ip)[:])))

  // Reject invalid IPv6 literals (including %zone on plain parse)
  for
    bad in [
      "", "1:2:3", "1::2::3", ":::1", "fe80::1%", "fe80::1%1", "fe80::1%eth0", "gggg::1",
    ] {
    let ok = try {
      let _ = @Net.Ipv6Address::parse(bad[:])
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }
}

///|
test "Net/MacAddress, InetAddress, UnixPathAddress, and NetSocketAddress" {
  let mac = @Net.MacAddress::parse("AA:BB:CC:DD:EE:FF")
  assert_eq(mac.to_string(), "aa:bb:cc:dd:ee:ff")
  let dash_rejected = try {
    let _ = @Net.MacAddress::parse("AA-BB-CC-DD-EE-FF")
    false
  } catch {
    _ => true
  }
  assert_true(dash_rejected)
  assert_eq(@Net.MacAddress::from_bytes(mac.to_bytes()[:]), mac)
  assert_true(mac.is_unicast())
  assert_true(mac.is_locally_administered())
  let bcast = @Net.MacAddress::parse("ff:ff:ff:ff:ff:ff")
  assert_true(bcast.is_broadcast())
  assert_true(bcast.is_multicast())

  let inet4 = @Net.inet_address_from_string("127.0.0.1:8080")
  assert_eq(inet4.to_string(), "127.0.0.1:8080")
  assert_eq(inet4.port(), 8080)
  let inet6 = @Net.inet_address_from_string("[fe80::1%2]:443")
  assert_eq(inet6.to_string(), "[fe80::1%2]:443")
  assert_eq(inet6.format_host(), "fe80::1%2")

  let ifaces : Array[(String, ArrayView[@Net.NetworkInterfaceAddress])] = [
    (
      "en0",
      [
        { family: @Net.IpFamily::IPv4, scope_id: None, },
        { family: @Net.IpFamily::IPv6, scope_id: Some(2U), },
      ],
    ),
  ]
  let scope_map = @Net.scope_ids_from_interfaces(ifaces[:])
  assert_eq(scope_map.get("en0"), Some(2U))
  assert_eq(inet6.format_native_host(scope_map), "fe80::1%en0")
  assert_eq(inet6.format_native_host(scope_map, platform="win32"), "fe80::1%2")
  assert_eq(
    @Net.inet_address_from_host_string("fe80::1%en0", 443, scope_ids=scope_map),
    inet6,
  )
  assert_eq(@Net.format_multicast_interface(2U, scope_map), "::%en0")

  let unix = @Net.unix_path_address("/tmp/app.sock")
  assert_eq(unix.format_unix_path(), "unix:///tmp/app.sock")
  let sock_unix = @Net.NetSocketAddress::from_string("unix:///tmp/app.sock")
  assert_eq(sock_unix.format_url(), "unix:///tmp/app.sock")
  let sock_http = @Net.NetSocketAddress::from_string("127.0.0.1:80")
  assert_eq(sock_http.format_url(scheme="http"), "http://127.0.0.1")
  let sock_v6 = @Net.NetSocketAddress::from_string("[::1]:8443")
  assert_eq(sock_v6.format_url(scheme="https"), "https://[::1]:8443")
}

///|
test "Net/IpNetwork CIDR containment, masks, subnets, supernet, and BigInt size" {
  let net4 = @Net.Ipv4Network::parse("192.168.1.0/24")
  assert_eq(net4.network_address().to_string(), "192.168.1.0")
  assert_eq(net4.broadcast_address().to_string(), "192.168.1.255")
  assert_eq(net4.netmask().to_string(), "255.255.255.0")
  assert_eq(net4.hostmask().to_string(), "0.0.0.255")
  assert_eq(net4.size(), BigInt::from_int(256))
  assert_true(net4.contains(@Net.Ipv4Address::parse("192.168.1.100")))
  assert_false(net4.contains(@Net.Ipv4Address::parse("192.168.2.1")))

  // Strict make rejects non-zero host bits; from_address truncates
  let strict_bad = try {
    let _ = @Net.Ipv4Network::parse("192.168.1.5/24")
    true
  } catch {
    _ => false
  }
  assert_false(strict_bad)
  let from_host = @Net.Ipv4Network::from_address(
    @Net.Ipv4Address::parse("192.168.1.5"),
    24,
  )
  assert_eq(from_host, net4)

  // Subnets & supernet
  let subs = net4.subnets()
  assert_eq(subs.length(), 2)
  assert_eq(subs[0].to_string(), "192.168.1.0/25")
  assert_eq(subs[1].to_string(), "192.168.1.128/25")
  assert_true(subs[0].is_subnet_of(net4))
  assert_true(net4.is_supernet_of(subs[1]))
  assert_true(net4.overlaps(subs[0]))
  assert_false(subs[0].overlaps(subs[1]))
  assert_eq(subs[1].supernet(), net4)

  // IPv6 CIDR + exact 128-bit BigInt size
  let net6 = @Net.Ipv6Network::parse("2001:db8::/32")
  assert_true(net6.contains(@Net.Ipv6Address::parse("2001:db8:abcd::1")))
  assert_false(net6.contains(@Net.Ipv6Address::parse("2001:db9::1")))
  assert_eq(
    net6.broadcast_address().to_string(),
    "2001:db8:ffff:ffff:ffff:ffff:ffff:ffff",
  )
  assert_eq(net6.size(), BigInt::from_int(1) << 96)
  let subs6 = net6.subnets()
  assert_eq(subs6.length(), 2)
  assert_eq(subs6[0].to_string(), "2001:db8::/33")
  assert_eq(subs6[1].to_string(), "2001:db8:8000::/33")
  assert_eq(subs6[1].supernet(), net6)

  // Unified IpNetwork + IpInterface
  let iface = @Net.IpInterface::from_string("10.20.30.40/16")
  assert_eq(iface.address().to_string(), "10.20.30.40")
  assert_eq(iface.prefix_length(), 16)
  assert_eq(iface.network().to_string(), "10.20.0.0/16")
  let iface_no_prefix = @Net.IpInterface::from_string("2001:db8::5")
  assert_eq(iface_no_prefix.prefix_length(), 128)
  let req_fail = try {
    let _ = @Net.IpInterface::from_string("10.0.0.1", require_prefix=true)
    true
  } catch {
    _ => false
  }
  assert_false(req_fail)
}

///|
test "Net/Host DomainName, Punycode, HostPort, and parse_hosts_file" {
  let d = @Net.domain_name_from_string("Example.COM")
  assert_eq(d.to_string(), "example.com")
  assert_false(d.is_fully_qualified())
  assert_eq(d.to_fully_qualified().to_string(), "example.com.")
  assert_eq(d.to_fully_qualified().to_relative(), d)
  assert_eq(d.labels(), ["example", "com"])

  let svc = @Net.domain_name_from_string("_http._tcp.Example.org.")
  assert_true(svc.is_fully_qualified())
  assert_eq(svc.to_string(), "_http._tcp.example.org.")

  // Pure-MoonBit RFC 3492 Punycode
  let idn = @Net.domain_name_from_string("bücher.example")
  assert_eq(idn.to_string(), "xn--bcher-kva.example")

  // Reject IPv4-like numeric TLD and invalid labels
  for bad in ["1.2.3.4", "-bad.com", "bad-.com", "a..b", ""] {
    let ok = try {
      let _ = @Net.DomainName::from_string(bad[:])
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }

  // Host & HostPort
  let hp_v6 = @Net.host_port_from_string("[::1]:8080")
  assert_eq(@Net.format_host_port(hp_v6), "[::1]:8080")
  assert_true(hp_v6.host.is_ip())
  let hp_v4 = @Net.host_port_from_string("127.0.0.1:80")
  assert_eq(@Net.format_host_port(hp_v4), "127.0.0.1:80")
  let hp_dom = @Net.host_port_from_string("API.Example.com:443")
  assert_eq(@Net.format_host_port(hp_dom), "api.example.com:443")
  assert_true(hp_dom.host.is_domain())

  // Hosts file parser
  let table = @Net.parse_hosts_file(
    "127.0.0.1 localhost\n::1 localhost ip6-localhost # loopback\n# comment\n",
  )
  let lh_key = @Net.domain_name_from_string("localhost")
  assert_eq(table.get(lh_key).map(a => a.length()), Some(2))
}

///|
async test "Net/Dns records, reverse PTR, NameServer, static DnsResolver, and AddressResolver" {
  assert_eq(@Net.record_types().length(), 12)
  assert_eq(
    @Net.reverse_name(@Net.ip_from_string("192.0.2.1")).to_string(),
    "1.2.0.192.in-addr.arpa",
  )
  assert_eq(
    @Net.reverse_name(@Net.ip_from_string("2001:db8::1")).to_string(),
    "1.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.8.b.d.0.1.0.0.2.ip6.arpa",
  )

  assert_eq(
    @Net.name_server_from_string("192.0.2.53").to_string(),
    "192.0.2.53:53",
  )
  assert_eq(
    @Net.name_server_from_string("2001:db8::53").to_string(),
    "[2001:db8::53]:53",
  )
  assert_eq(
    @Net.name_server_from_string("[2001:db8::53]:5353").to_string(),
    "[2001:db8::53]:5353",
  )

  let rec_a = @Net.make_record(
    @Net.DnsRecord::A(@Net.Ipv4Address::parse("10.0.0.5")),
  )
  let rec_aaaa = @Net.make_record(
    @Net.DnsRecord::AAAA(@Net.Ipv6Address::parse("2001:db8::5")),
  )
  let rec_txt = @Net.make_record(@Net.DnsRecord::TXT(chunks=["v=spf1 -all"]))
  let rec_mx = @Net.make_record(
    @Net.DnsRecord::MX(
      priority=10,
      exchange=@Net.domain_name_from_string("mail.example.com"),
    ),
  )
  let rec_srv = @Net.make_record(
    @Net.DnsRecord::SRV(
      priority=10,
      weight=20,
      port=443,
      target=@Net.domain_name_from_string("svc.example.com"),
    ),
  )
  let rec_caa = @Net.make_record(
    @Net.DnsRecord::CAA(critical=true, tag="issue", value="letsencrypt.org"),
  )
  assert_eq(@Net.format_record(rec_a), "A 10.0.0.5")
  assert_eq(@Net.format_record(rec_txt), "TXT \"v=spf1 -all\"")
  assert_eq(@Net.format_record(rec_mx), "MX 10 mail.example.com")
  assert_eq(@Net.format_record(rec_srv), "SRV 10 20 443 svc.example.com")
  assert_eq(@Net.format_record(rec_caa), "CAA 128 issue \"letsencrypt.org\"")

  let hosts : Array[(String, ArrayView[String])] = [
    ("db.internal", ["10.0.0.5", "2001:db8::5"]),
    ("ll.internal", ["fe80::1"]),
  ]
  let records : Array[(String, ArrayView[@Net.DnsRecord])] = [
    ("app.internal", [rec_a, rec_aaaa, rec_txt, rec_mx]),
  ]
  let dns = @Net.DnsResolver::make_static(hosts=hosts[:], records=records[:])

  assert_eq(expect_ok_net(dns.lookup("DB.internal.")).length(), 2)
  assert_eq(
    expect_ok_net(dns.lookup("db.internal", family=@Net.IpFamily::IPv4)),
    [@Net.ip_from_string("10.0.0.5")],
  )
  assert_eq(expect_ok_net(dns.resolve_a("app.internal")), [
    @Net.Ipv4Address::parse("10.0.0.5"),
  ])
  assert_eq(expect_ok_net(dns.resolve_aaaa("app.internal")), [
    @Net.Ipv6Address::parse("2001:db8::5"),
  ])
  assert_eq(
    expect_ok_net(dns.resolve("app.internal", @Net.DnsRecordType::TXT)),
    [rec_txt],
  )
  assert_eq(expect_ok_net(dns.reverse(@Net.ip_from_string("10.0.0.5"))), [
    @Net.domain_name_from_string("db.internal"),
  ])
  assert_true(
    dns.lookup("missing.internal") is Failure(DnsError(reason=NotFound, ..)),
  )

  // AddressResolver with static DnsResolver & scope lookup
  let resolver = @Net.AddressResolver::make(dns, scope_id=zone => {
    if zone == "en0" {
      Success(Some(4U))
    } else {
      Success(None)
    }
  })
  let resolved_first = expect_ok_net(resolver.resolve("db.internal:5432"))
  assert_eq(resolved_first.to_string(), "10.0.0.5:5432")
  let resolved_all = expect_ok_net(resolver.resolve_all("db.internal:5432"))
  assert_eq(resolved_all.length(), 2)
  let resolved_zone = expect_ok_net(resolver.resolve("[fe80::1%en0]:80"))
  assert_eq(resolved_zone.to_string(), "[fe80::1%4]:80")
  // Link-local IPv6 from DNS lookup is filtered out -> fails with InvalidAddress
  assert_true(resolver.resolve("ll.internal:80") is Failure(InvalidAddress(_)))

  // Layer wiring: DnsResolver::layer_static -> AddressResolver::layer
  let scope = @Async.AsyncScope::new()
  let dns_ctx = match
    @Net.DnsResolver::layer_static(hosts=hosts[:]).build_scoped(scope) {
    ExitSuccess(c) => c
    _ => fail("expected dns layer build success")
  }
  let res_ctx = match
    @Net.AddressResolver::layer().build_scoped(scope, input=dns_ctx) {
    ExitSuccess(c) => c
    _ => fail("expected resolver layer build success")
  }
  guard res_ctx.get(@Net.AddressResolver::tag()) is Some(layer_resolver) else {
    fail("missing AddressResolver in context")
  }
  assert_eq(
    expect_ok_net(layer_resolver.resolve("db.internal:5432")).to_string(),
    "10.0.0.5:5432",
  )
  let _ = scope.close_sequential(Succeeded, 5000)
}

///|
async test "Net/DatagramSocket::pair loopback, truncation, BackingDatagramSocket, and Socket channels" {
  let (a, b) = @Net.DatagramSocket::pair()
  assert_false(a.is_closed())
  assert_eq(a.local_address().port(), 40001)
  assert_eq(b.local_address().port(), 40002)

  let _ = expect_ok_net(a.send_string("hello-udp", b.local_address()))
  let pkt = expect_ok_net(b.receive())
  assert_eq(pkt.payload_string(), "hello-udp")
  assert_eq(pkt.address, a.local_address())

  // Truncation via max_len
  let _ = expect_ok_net(b.send_string("0123456789", a.local_address()))
  let short_pkt = expect_ok_net(a.receive(max_len=4))
  assert_eq(short_pkt.payload_string(), "0123")

  a.close()
  b.close()
  assert_true(a.is_closed())
  assert_true(
    a.send_string("after-close", b.local_address())
    is Failure(DatagramClosedError(_)),
  )

  // BackingDatagramSocket + AsyncScope finalizer
  let closed_flag : Ref[Bool] = { val: false, }
  let backing = @Net.BackingDatagramSocket::make(
    local_address=@Net.inet_address_from_string("127.0.0.1:9999"),
    send=(_p, _t) => Success(()),
    receive=_m => Failure(DatagramClosedError("empty")),
    close=() => closed_flag.val = true,
  )
  let scope = @Async.AsyncScope::new()
  let wrapped = @Net.DatagramSocket::make_from_backing_socket(backing, scope~)
  assert_false(wrapped.is_closed())
  let _ = scope.close_sequential(Succeeded, 5000)
  assert_true(closed_flag.val)
  assert_true(wrapped.is_closed())

  // Socket::to_channel_string, to_channel_with, and make_channel over loopback pair
  let (s1, s2) = @Net.Socket::pair()
  let echoed : Ref[Array[String]] = { val: [], }
  @async.with_task_group(tg => {
    tg.spawn_bg(() => {
      ignore(s2.run_string(async fn(msg) { s2.write_string("echo:" + msg) }))
    })
    let inputs : Array[String] = ["alpha", "beta"]
    let upstream : @Stream.Channel[
      String,
      Unit,
      @Net.SocketError,
      Unit,
      Unit,
      Unit,
    ] = @Stream.Channel::from_stream(@Stream.Stream::from_view(inputs[:]))
    let piped = upstream.pipe_to(s1.to_channel_string())
    echoed.val = expect_ok_net(piped.to_stream().run_collect())
  })
  assert_eq(echoed.val, ["echo:alpha", "echo:beta"])
  s1.close()
  s2.close()

  // Socket::to_channel_with + Socket::make_channel
  let (c1, c2) = @Net.Socket::pair()
  let ctx = @Layer.Context::empty().add(@Net.Socket::tag(), c1)
  let from_ctx = @Net.Socket::make_channel(ctx)
  let bytes_out : Ref[Array[Bytes]] = { val: [], }
  @async.with_task_group(tg => {
    tg.spawn_bg(() => ignore(c2.run(async fn(chunk) { c2.write(chunk) })))
    let bs : Array[Bytes] = [b"ping"]
    let up : @Stream.Channel[Bytes, Unit, @Net.SocketError, Unit, Unit, Unit] = @Stream.Channel::from_stream(
      @Stream.Stream::from_view(bs[:]),
    )
    bytes_out.val = expect_ok_net(
      up.pipe_to(from_ctx).to_stream().run_collect(),
    )
  })
  assert_eq(bytes_out.val, [b"ping"])
  c1.close()
  c2.close()

  // to_channel_with maps upstream error type
  let (e1, e2) = @Net.Socket::pair()
  let up_fail : @Stream.Channel[Bytes, Unit, String, Unit, Unit, Unit] = @Stream.Channel::fail(
    "boom",
  )
  let mapped = up_fail.pipe_to(
    e1.to_channel_with(msg => @Net.SocketError::WriteError(msg)),
  )
  let fail_res = mapped.to_stream().run_collect()
  assert_true(fail_res is Failure(WriteError("boom")))
  e1.close()
  e2.close()

  // make_channel without Socket in Context fails with OpenError
  let missing_ch = @Net.Socket::make_channel(@Layer.Context::empty())
  let empty_in : @Stream.Channel[
    Bytes,
    Unit,
    @Net.SocketError,
    Unit,
    Unit,
    Unit,
  ] = @Stream.Channel::empty()
  assert_true(
    empty_in.pipe_to(missing_ch).to_stream().run_collect()
    is Failure(OpenError(_)),
  )
}
