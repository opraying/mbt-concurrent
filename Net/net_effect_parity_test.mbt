///|
fn[A, E : @debug.Debug] parity_ok_net(
  out : @Concurrent.Outcome[A, E],
) -> A raise {
  match out {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("expected Success, got Failure(\{@debug.to_string(e)})")
    Interrupted(r) | InterruptedWithCleanup(r, _) =>
      fail("expected Success, got Interrupted(\{@debug.to_string(r)})")
    Defect(d) => fail("expected Success, got Defect(\{d.message})")
  }
}

///|
test "Net/Effect NetAddress IPv4 strict dotted decimal & malformed inputs" {
  let v4 = @Net.ipv4_from_string("1.2.3.4")
  assert_eq(@Net.format_ip(@Net.IpAddress::V4(v4)), "1.2.3.4")
  assert_eq(
    @Net.ipv4_to_octets(@Net.Ipv4Address::from_octets(127, 0, 0, 1)),
    (b'\x7f', b'\x00', b'\x00', b'\x01'),
  )
  assert_eq(@Net.width(@Net.IpAddress::V4(v4)), 32)
  assert_eq(@Net.family_of(@Net.IpAddress::V4(v4)), @Net.IpFamily::IPv4)

  for
    bad in [
      "", "127.1", "127.0.0.1.2", ".1.2.3", "1..2.3", "-1.2.3.4", "+1.2.3.4", " 1.2.3.4",
      "01.2.3.4", "001.002.003.004", "0x7f.0.0.1", "256.0.0.1",
    ] {
    let ok = try {
      let _ = @Net.ipv4_from_string(bad[:])
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }
}

///|
test "Net/Effect NetAddress IPv6 canonical compression, embedded IPv4, & rejects %zone on plain parse" {
  let cases : Array[(String, String)] = [
    ("0:0:0:0:0:0:0:0", "::"),
    ("0:0:0:0:0:0:0:1", "::1"),
    ("2001:0DB8:0000:0000:0001:0000:0000:0001", "2001:db8::1:0:0:1"),
    ("2001:db8:0:1:0:0:0:1", "2001:db8:0:1::1"),
    ("2001:0:0:1:0:0:1:1", "2001::1:0:0:1:1"),
    ("::ffff:192.0.2.128", "::ffff:192.0.2.128"),
    ("::192.0.2.128", "::c000:280"),
    ("2001:db8::192.0.2.1", "2001:db8::c000:201"),
  ]
  for pair in cases {
    let parsed = @Net.ipv6_from_string(pair.0[:])
    assert_eq(@Net.format_ip(@Net.IpAddress::V6(parsed)), pair.1)
    assert_eq(parsed, @Net.ipv6_from_string(pair.1[:]))
  }

  // Plain Ipv6Address::parse rejects %zone and malformed forms
  for
    bad in [
      "", ":", ":::1", "1::2::3", "1:2:3:4:5:6:7", "1:2:3:4:5:6:7:8:9", "1:2:3:4:5:6:7:8::",
      "1:2:3:4:5:6:7::8", "gggg::1", "[::1]", "fe80::1%1", "fe80::1%eth0", "::ffff:999.1.1.1",
      "::ffff:192.000.2.1", "::ffff:1.2.3", "192.0.2.1::",
    ] {
    let ok = try {
      let _ = @Net.ipv6_from_string(bad[:])
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }

  // Scoped IPv6 literal still accepts %zone
  let scoped = @Net.scoped_ipv6_literal_from_string("FE80:0::1%eth0")
  assert_eq(scoped.to_string(), "fe80::1%eth0")
  assert_eq(scoped.zone_id(), Some("eth0"))
}

///|
test "Net/Effect NetAddress IPv6 equality, hash, octets, mapped IPv4, & address classifications" {
  let expanded = @Net.ipv6_from_string("2001:db8:0:0:0:0:0:1")
  let compressed = @Net.ipv6_from_string("2001:db8::1")
  assert_eq(expanded, compressed)
  assert_eq(Hash::hash(expanded), Hash::hash(compressed))
  assert_eq(@Net.ipv6_to_octets(compressed), [
    b'\x20', b'\x01', b'\x0d', b'\xb8', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00',
    b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x01',
  ])

  let ipv4 = @Net.ipv4_from_string("192.0.2.128")
  let mapped = ipv4.to_ipv4_mapped()
  assert_true(mapped.is_ipv4_mapped())
  assert_eq(mapped.from_ipv4_mapped(), Some(ipv4))
  assert_eq(@Net.ipv6_from_string("::1").from_ipv4_mapped(), None)
  assert_eq(@Net.IpAddress::V6(mapped).to_canonical(), @Net.IpAddress::V4(ipv4))

  // Classification boundaries
  assert_true(@Net.ip_from_string("0.0.0.0").is_unspecified())
  assert_true(@Net.ip_from_string("::").is_unspecified())
  assert_true(@Net.ip_from_string("127.255.255.255").is_loopback())
  assert_false(@Net.ip_from_string("128.0.0.0").is_loopback())
  assert_true(@Net.ip_from_string("224.0.0.0").is_multicast())
  assert_false(@Net.ip_from_string("223.255.255.255").is_multicast())
  assert_true(@Net.ip_from_string("ff00::").is_multicast())
  assert_true(@Net.ipv4_from_string("255.255.255.255").is_broadcast())
  assert_false(@Net.ipv4_from_string("255.255.255.254").is_broadcast())
  assert_true(@Net.ip_from_string("169.254.255.255").is_link_local())
  assert_false(@Net.ip_from_string("169.255.0.0").is_link_local())
  assert_true(@Net.ip_from_string("febf::").is_link_local())
  assert_false(@Net.ip_from_string("fec0::").is_link_local())
  assert_true(@Net.ipv4_from_string("10.255.255.255").is_private())
  assert_true(@Net.ipv4_from_string("172.31.255.255").is_private())
  assert_false(@Net.ipv4_from_string("172.32.0.0").is_private())
  assert_true(@Net.ipv6_from_string("fc00::").is_unique_local())
  assert_false(@Net.ipv6_from_string("fe00::").is_unique_local())
}

///|
test "Net/Effect NetAddress MAC strict colon-only parsing, formatting, & IEEE bit classifications" {
  let addr = @Net.MacAddress::parse("02:0A:0b:0C:0d:0E")
  assert_eq(@Net.format_mac_address(addr), "02:0a:0b:0c:0d:0e")
  assert_eq(@Net.mac_address_to_octets(addr), [
    b'\x02', b'\x0a', b'\x0b', b'\x0c', b'\x0d', b'\x0e',
  ])
  assert_eq(
    Hash::hash(addr),
    Hash::hash(@Net.MacAddress::parse("02:0a:0b:0c:0d:0e")),
  )

  for
    bad in [
      "", "00:11:22:33:44", "00:11:22:33:44:55:66", "0:11:22:33:44:55", "00-11-22-33-44-55",
      "0011.2233.4455", "gg:11:22:33:44:55",
    ] {
    let ok = try {
      let _ = @Net.MacAddress::parse(bad[:])
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }

  assert_true(@Net.MacAddress::parse("ff:ff:ff:ff:ff:ff").is_broadcast())
  assert_true(@Net.MacAddress::parse("01:00:5e:00:00:01").is_multicast())
  assert_false(@Net.MacAddress::parse("01:00:5e:00:00:01").is_unicast())
  assert_true(@Net.MacAddress::parse("00:00:5e:00:53:01").is_unicast())
  assert_true(
    @Net.MacAddress::parse("02:00:00:00:00:01").is_locally_administered(),
  )
  assert_false(
    @Net.MacAddress::parse("02:00:00:00:00:01").is_universally_administered(),
  )
  assert_true(
    @Net.MacAddress::parse("00:00:5e:00:53:01").is_universally_administered(),
  )
}

///|
test "Net/Effect NetAddress InetAddress, scoped IPv6 literals, native host & multicast formatting" {
  let v4 = @Net.inet_address_from_string("192.0.2.1:443")
  assert_eq(@Net.format_inet(v4), "192.0.2.1:443")
  assert_eq(v4.port(), 443)
  let v6 = @Net.inet_address_from_string("[fe80::1%2]:8080")
  assert_eq(@Net.format_inet(v6), "[fe80::1%2]:8080")
  assert_eq(v6.format_host(), "fe80::1%2")
  assert_eq(
    @Net.format_url_host(@Net.ip_from_string("2001:db8::1")),
    "[2001:db8::1]",
  )

  let scope_map : Map[String, UInt32] = Map([("eth0", 2U)])
  assert_eq(v6.format_native_host(scope_map), "fe80::1%eth0")
  assert_eq(v6.format_native_host(scope_map, platform="win32"), "fe80::1%2")
  assert_eq(@Net.format_multicast_interface(0U, scope_map), "::")
  assert_eq(@Net.format_multicast_interface(2U, scope_map), "::%eth0")
  assert_eq(
    @Net.format_multicast_interface(2U, scope_map, platform="win32"),
    "::%2",
  )

  for
    bad in [
      "", "127.0.0.1", "127.0.0.1:65536", "127.0.0.1:080", "::1:80", "[127.0.0.1]:80",
      "[fe80::1%eth0]:80",
    ] {
    let ok = try {
      let _ = @Net.inet_address_from_string(bad[:])
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }
}

///|
test "Net/Effect NetAddress UnixPathAddress & NetSocketAddress URL formatting" {
  let unix = @Net.unix_path_address("/var/run/app.sock")
  assert_eq(@Net.format_unix_path(unix), "unix:///var/run/app.sock")
  let sock_u = @Net.NetSocketAddress::from_string("unix:///var/run/app.sock")
  assert_eq(@Net.format_url(sock_u), "unix:///var/run/app.sock")
  let sock_http = @Net.NetSocketAddress::from_string("10.0.0.1:80")
  assert_eq(@Net.format_url(sock_http, scheme="http"), "http://10.0.0.1")
  let sock_https = @Net.NetSocketAddress::from_string("[2001:db8::1]:443")
  assert_eq(
    @Net.format_url(sock_https, scheme="https"),
    "https://[2001:db8::1]",
  )
  let sock_custom = @Net.NetSocketAddress::from_string("[2001:db8::1]:8443")
  assert_eq(
    @Net.format_url(sock_custom, scheme="https"),
    "https://[2001:db8::1]:8443",
  )
}

///|
test "Net/Effect IpNetwork strict CIDR validation, truncation, masks, & exact BigInt counts" {
  let v4_all = @Net.Ipv4Network::parse("0.0.0.0/0")
  assert_eq(v4_all.network_address().to_string(), "0.0.0.0")
  assert_eq(v4_all.broadcast_address().to_string(), "255.255.255.255")
  assert_eq(v4_all.size(), BigInt::from_int(1) << 32)

  let v6_all = @Net.Ipv6Network::parse("::/0")
  assert_eq(v6_all.size(), BigInt::from_int(1) << 128)
  assert_eq(
    v6_all.last_address().to_string(),
    "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff",
  )

  assert_eq(
    @Net.Ipv4Network::from_address(@Net.ipv4_from_string("192.0.2.255"), 25).to_string(),
    "192.0.2.128/25",
  )
  assert_eq(
    @Net.Ipv6Network::from_address(
      @Net.ipv6_from_string("2001:db8:0:1:ffff::1"),
      65,
    ).to_string(),
    "2001:db8:0:1:8000::/65",
  )

  for
    bad in [
      "1.2.3.4", "1.2.3.4/", "/24", "1.2.3.4/+24", "1.2.3.4/024", "1.2.3.4/33", "10.1.2.3/8",
      "2001:db8::1/32",
    ] {
    let ok = try {
      let _ = @Net.IpNetwork::from_string(bad[:])
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }
}

///|
test "Net/Effect IpNetwork containment, overlaps, subnets, & supernet algebra" {
  let net = @Net.Ipv4Network::parse("192.0.2.0/25")
  assert_true(net.contains(@Net.ipv4_from_string("192.0.2.0")))
  assert_true(net.contains(@Net.ipv4_from_string("192.0.2.127")))
  assert_false(net.contains(@Net.ipv4_from_string("192.0.2.128")))

  let subs = net.subnets(new_prefix=26)
  assert_eq(subs.length(), 2)
  assert_eq(subs[0].to_string(), "192.0.2.0/26")
  assert_eq(subs[1].to_string(), "192.0.2.64/26")
  assert_true(net.overlaps(subs[1]))
  assert_false(subs[0].overlaps(subs[1]))
  assert_eq(subs[1].supernet(new_prefix=25).to_string(), "192.0.2.0/25")
}

///|
test "Net/Effect IpInterface default full-width prefix, host-bit preservation, & containing network" {
  let bare4 = @Net.IpInterface::from_string("192.0.2.1")
  assert_eq(bare4.to_string(), "192.0.2.1/32")
  let bare6 = @Net.IpInterface::from_string("2001:db8::1")
  assert_eq(bare6.to_string(), "2001:db8::1/128")

  let iface = @Net.Ipv4Interface::from_string("10.1.2.3/8")
  assert_eq(iface.to_string(), "10.1.2.3/8")
  assert_eq(iface.network().to_string(), "10.0.0.0/8")

  let iface6 = @Net.Ipv6Interface::from_string(
    "2001:0DB8:0000:0000:0000:0000:0000:0001/64",
  )
  assert_eq(iface6.to_string(), "2001:db8::1/64")
  assert_eq(iface6.network().to_string(), "2001:db8::/64")
}

///|
test "Net/Effect Host DomainName normalization, IDNA full case-folding, & pre-encoded xn-- validation" {
  // Basic normalization + underscore service labels + trailing dot
  assert_eq(
    @Net.domain_name_from_string("Example.COM.").to_string(),
    "example.com.",
  )
  assert_eq(
    @Net.domain_name_from_string("_pg._tcp.DB.internal").to_string(),
    "_pg._tcp.db.internal",
  )
  assert_eq(@Net.domain_name_from_string(".").to_string(), ".")

  // Full Unicode case-folding across Latin-1, Latin-Ext, Cyrillic, Greek, fullwidth
  assert_eq(
    @Net.domain_name_from_string("Bücher.Example").to_string(),
    "xn--bcher-kva.example",
  )
  assert_eq(
    @Net.domain_name_from_string("MÜNCHEN.de").to_string(),
    "xn--mnchen-3ya.de",
  )
  assert_eq(
    @Net.domain_name_from_string("ČESKÝ.example").to_string(),
    @Net.domain_name_from_string("český.example").to_string(),
  )
  assert_eq(
    @Net.domain_name_from_string("МОСКВА.example").to_string(),
    @Net.domain_name_from_string("москва.example").to_string(),
  )
  assert_eq(
    @Net.domain_name_from_string("ΕΛΛΆΔΑ.example").to_string(),
    @Net.domain_name_from_string("ελλάδα.example").to_string(),
  )
  assert_eq(
    @Net.domain_name_from_string("ＥＸＡＭＰＬＥ。com").to_string(),
    "example.com",
  )

  // Valid pre-encoded xn-- labels pass and normalize to lowercase
  assert_eq(
    @Net.domain_name_from_string("XN--Bcher-KVA.example").to_string(),
    "xn--bcher-kva.example",
  )

  // Invalid pre-encoded xn-- labels & malformed domain names are rejected
  for
    bad in [
      "", "a..b", "-bad.com", "bad-.com", "a b.com", "1.2.3.4", "xn--.example", "xn--foo-.example",
      "xn--a.example", "xn--bcher-kv.example", "xn---a.example", "xn--999999999999999.example",
      "-bücher.example", "bücher-.example",
    ] {
    let ok = try {
      let _ = @Net.domain_name_from_string(bad[:])
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }
}

///|
test "Net/Effect Host parsing, HostPort formatting, equality/hash, & bracket validation" {
  assert_true(@Net.host_from_string("10.0.0.5").is_ip())
  assert_eq(@Net.host_from_string("FE80:0::1%eth0").format(), "fe80::1%eth0")
  assert_eq(@Net.host_from_string("DB.internal").format(), "db.internal")
  let scoped_v4_ok = try {
    let _ = @Net.host_from_string("10.0.0.1%eth0")
    true
  } catch {
    _ => false
  }
  assert_false(scoped_v4_ok)

  assert_eq(
    @Net.format_host_port(@Net.host_port_from_string("DB.internal:5432")),
    "db.internal:5432",
  )
  assert_eq(
    @Net.format_host_port(@Net.host_port_from_string("[2001:DB8::1]:443")),
    "[2001:db8::1]:443",
  )
  assert_eq(
    @Net.format_host_port(@Net.host_port_from_string("[fe80::1%eth0]:80")),
    "[fe80::1%eth0]:80",
  )

  let a = @Net.host_port_from_string("example.com:80")
  let b = @Net.host_port_from_string("EXAMPLE.com:80")
  assert_eq(a, b)
  assert_eq(Hash::hash(a), Hash::hash(b))

  for bad in ["example.com", "example.com:65536", "::1:80", "[example.com]:80"] {
    let ok = try {
      let _ = @Net.host_port_from_string(bad[:])
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }
}

///|
test "Net/Effect Host parse_hosts_file skips scoped IPv6 fe80::1%eth0, comments, & malformed lines" {
  let content =
    #|127.0.0.1   localhost
    #|::1         localhost ip6-localhost # loopback
    #|# 192.0.2.9 commented.example
    #|192.0.2.1   DB.Example.  db
    #|192.0.2.1   db
    #|fe80::1%eth0 router
    #|not-an-ip   ignored.example
    #|192.0.2.2   bad..name good.example
    #|192.0.2.3
  let hosts = @Net.parse_hosts_file(content[:])
  assert_eq(
    hosts
    .get(@Net.domain_name_from_string("localhost"))
    .map(xs => xs.map(a => @Net.format_ip(a))),
    Some(["127.0.0.1", "::1"]),
  )
  assert_eq(
    hosts
    .get(@Net.domain_name_from_string("ip6-localhost"))
    .map(xs => xs.map(a => @Net.format_ip(a))),
    Some(["::1"]),
  )
  assert_eq(
    hosts
    .get(@Net.domain_name_from_string("db.example"))
    .map(xs => xs.map(a => @Net.format_ip(a))),
    Some(["192.0.2.1"]),
  )
  assert_eq(
    hosts
    .get(@Net.domain_name_from_string("db"))
    .map(xs => xs.map(a => @Net.format_ip(a))),
    Some(["192.0.2.1"]),
  )
  assert_eq(
    hosts
    .get(@Net.domain_name_from_string("good.example"))
    .map(xs => xs.map(a => @Net.format_ip(a))),
    Some(["192.0.2.2"]),
  )
  // Scoped IPv6 line must be skipped
  assert_eq(hosts.get(@Net.domain_name_from_string("router")), None)
  assert_eq(hosts.get(@Net.domain_name_from_string("commented.example")), None)
  assert_eq(hosts.get(@Net.domain_name_from_string("ignored.example")), None)
}

///|
test "Net/Effect Dns format_record TXT UTF-8 byte escapes (\\195\\188) & PTR space escaping (\\032)" {
  let txt = @Net.make_record(@Net.DnsRecord::TXT(chunks=["a \"b\"", "ü"]))
  assert_eq(@Net.format_record(txt), "TXT \"a \\\"b\\\"\" \"\\195\\188\"")

  let ptr = @Net.make_record(
    @Net.DnsRecord::PTR(host="Office Printer._ipp._tcp.local."),
  )
  assert_eq(@Net.format_record(ptr), "PTR Office\\032Printer._ipp._tcp.local.")

  let srv = @Net.make_record(
    @Net.DnsRecord::SRV(
      priority=10,
      weight=5,
      port=5432,
      target=@Net.domain_name_from_string("db.internal"),
    ),
  )
  assert_eq(@Net.format_record(srv), "SRV 10 5 5432 db.internal")

  let caa = @Net.make_record(
    @Net.DnsRecord::CAA(critical=false, tag="issue", value="ü.example"),
  )
  assert_eq(@Net.format_record(caa), "CAA 0 issue \"\\195\\188.example\"")
}

///|
test "Net/Effect Dns make_record validation, reverse_name, & NameServer parsing including fe80::1%2" {
  // Invalid records rejected
  let bad_srv = try {
    let _ = @Net.make_record(
      @Net.DnsRecord::SRV(
        priority=0,
        weight=0,
        port=70000,
        target=@Net.domain_name_from_string("a.b"),
      ),
    )
    true
  } catch {
    _ => false
  }
  assert_false(bad_srv)

  let bad_ptr = try {
    let _ = @Net.make_record(@Net.DnsRecord::PTR(host=""))
    true
  } catch {
    _ => false
  }
  assert_false(bad_ptr)

  // Reverse lookup names
  assert_eq(
    @Net.reverse_name(@Net.ip_from_string("192.0.2.1")).to_string(),
    "1.2.0.192.in-addr.arpa",
  )
  assert_eq(
    @Net.reverse_name(@Net.ip_from_string("2001:db8::567:89ab")).to_string(),
    "b.a.9.8.7.6.5.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.8.b.d.0.1.0.0.2.ip6.arpa",
  )

  // NameServer parsing (including scoped IPv6 with numeric zone)
  assert_eq(
    @Net.name_server_from_string("192.0.2.53").to_string(),
    "192.0.2.53:53",
  )
  assert_eq(
    @Net.name_server_from_string("192.0.2.53:5353").to_string(),
    "192.0.2.53:5353",
  )
  assert_eq(
    @Net.name_server_from_string("2001:db8::53").to_string(),
    "[2001:db8::53]:53",
  )
  assert_eq(
    @Net.name_server_from_string("[2001:db8::53]:5353").to_string(),
    "[2001:db8::53]:5353",
  )
  assert_eq(
    @Net.name_server_from_string("fe80::1%2").to_string(),
    "[fe80::1%2]:53",
  )
  for
    bad in [
      "ns.example", "ns.example:53", "192.0.2.53:", "[2001:db8::53]", "192.0.2.256",
      "",
    ] {
    let ok = try {
      let _ = @Net.name_server_from_string(bad[:])
      true
    } catch {
      _ => false
    }
    assert_false(ok)
  }
}

///|
async test "Net/Effect Dns service normalization, BadName errors, dedup/family filtering, & PTR-derived reverse" {
  let ip_10 = @Net.ip_from_string("10.0.0.1")
  let ip_v6_lo = @Net.ip_from_string("::1")
  let dns = @Net.DnsResolver::make(
    lookup=(host, _fam) => {
      if host.as_string() == "xn--bcher-kva.example." {
        Success([ip_10, ip_v6_lo, ip_10])
      } else {
        Success([])
      }
    },
    resolve=(host, _rt) => {
      if host.as_string() == "1.2.0.192.in-addr.arpa" {
        Success([
          @Net.DnsRecord::PTR(host="web.example.com."),
          @Net.DnsRecord::PTR(host="not a host.example.com."),
        ])
      } else {
        Success([])
      }
    },
  )

  // IDNA normalization + dedup + family filtering
  let all = parity_ok_net(dns.lookup("Bücher.Example."))
  assert_eq(all.map(a => @Net.format_ip(a)), ["10.0.0.1", "::1"])
  let v6 = parity_ok_net(
    dns.lookup("Bücher.Example.", family=@Net.IpFamily::IPv6),
  )
  assert_eq(v6.map(a => @Net.format_ip(a)), ["::1"])

  // Invalid domain reports BadName
  assert_true(dns.lookup("not a name") is Failure(DnsError(reason=BadName, ..)))
  assert_true(
    dns.resolve("not a name", @Net.DnsRecordType::TXT)
    is Failure(DnsError(reason=BadName, ..)),
  )

  // PTR-derived reverse skips invalid DNS-SD host names with spaces
  let rev = parity_ok_net(dns.reverse(@Net.ip_from_string("192.0.2.1")))
  assert_eq(rev.map(d => d.to_string()), ["web.example.com."])
}

///|
async test "Net/Effect AddressResolver resolve_all, passthrough for concrete InetAddress/UnixPathAddress, & link-local filtering" {
  let calls = Ref(0)
  let db_v4 = @Net.ip_from_string("10.0.0.5")
  let db_v6 = @Net.ip_from_string("fd00::5")
  let ll_v6 = @Net.ip_from_string("fe80::1")
  let ll_v4 = @Net.ip_from_string("169.254.0.7")
  let dns = @Net.DnsResolver::make(lookup=(host, _fam) => {
    calls.val += 1
    match host.to_relative().as_string() {
      "db.internal" => Success([db_v4, db_v6])
      "printer.local" => Success([ll_v6, ll_v4])
      _ => Success([])
    }
  })
  let resolver = @Net.AddressResolver::make(dns)

  // Passthrough for concrete InetAddress & UnixPathAddress never triggers DNS lookup
  let inet = @Net.inet_address_from_string("10.0.0.1:80")
  assert_eq(parity_ok_net(resolver.resolve_inet(inet)), [inet])
  assert_true(
    resolver.resolve_inet(inet, family=@Net.IpFamily::IPv6)
    is Failure(InvalidAddress(_)),
  )
  let unix = @Net.unix_path_address("/run/app.sock")
  assert_eq(parity_ok_net(resolver.resolve_unix(unix)), [unix])
  assert_eq(
    parity_ok_net(
      resolver.resolve_socket_address(
        @Net.NetSocketAddress::Unix(unix),
        family=@Net.IpFamily::IPv6,
      ),
    ),
    [@Net.NetSocketAddress::Unix(unix)],
  )
  assert_eq(
    parity_ok_net(
      resolver.resolve_socket_address(@Net.NetSocketAddress::Inet(inet)),
    ),
    [@Net.NetSocketAddress::Inet(inet)],
  )
  assert_eq(calls.val, 0)

  // Domain lookup attaches port and filters by family
  let all = parity_ok_net(resolver.resolve_all("DB.internal.:5432"))
  assert_eq(all.map(a => @Net.format_inet(a)), [
    "10.0.0.5:5432", "[fd00::5]:5432",
  ])
  let v4_only = parity_ok_net(
    resolver.resolve_all("db.internal:5432", family=@Net.IpFamily::IPv4),
  )
  assert_eq(v4_only.map(a => @Net.format_inet(a)), ["10.0.0.5:5432"])

  // Skips looked-up IPv6 link-local addresses
  let printer = parity_ok_net(resolver.resolve_all("printer.local:631"))
  assert_eq(printer.map(a => @Net.format_inet(a)), ["169.254.0.7:631"])
}

///|
async test "Net/Effect AddressResolver named IPv6 zones & TTL caching with deterministic Clock" {
  let lookups = Ref(0)
  let ip1 = @Net.ip_from_string("10.0.0.1")
  let ip2 = @Net.ip_from_string("10.0.0.2")
  let current_ip = Ref(ip1)
  let dns = @Net.DnsResolver::make(lookup=(_host, _fam) => {
    lookups.val += 1
    Success([current_ip.val])
  })
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let resolver = @Net.AddressResolver::make(
    dns,
    scope_id=name => {
      if name == "eth0" {
        Success(Some(2U))
      } else {
        Success(None)
      }
    },
    cache_ttl=@Concurrent.Duration::millis(500L),
    clock~,
  )

  // Named IPv6 zone resolution via scope_id callback
  let named = parity_ok_net(resolver.resolve_all("[fe80::1%eth0]:80"))
  assert_eq(named.map(a => @Net.format_inet(a)), ["[fe80::1%2]:80"])
  assert_true(
    resolver.resolve_all("[fe80::1%wlan0]:80") is Failure(InvalidAddress(_)),
  )
  assert_eq(lookups.val, 0)

  // First domain lookup populates cache
  let r1 = parity_ok_net(resolver.resolve_all("api.internal:443"))
  assert_eq(r1.map(a => @Net.format_inet(a)), ["10.0.0.1:443"])
  assert_eq(lookups.val, 1)

  // Within TTL window -> cache hit even though backing DNS changed
  current_ip.val = ip2
  clock.advance_ms(499L)
  let r2 = parity_ok_net(resolver.resolve_all("API.internal.:443"))
  assert_eq(r2.map(a => @Net.format_inet(a)), ["10.0.0.1:443"])
  assert_eq(lookups.val, 1)

  // After TTL expires -> re-queries backing DNS
  clock.advance_ms(1L)
  let r3 = parity_ok_net(resolver.resolve_all("api.internal:443"))
  assert_eq(r3.map(a => @Net.format_inet(a)), ["10.0.0.2:443"])
  assert_eq(lookups.val, 2)
}

///|
async test "Net/Effect Socket streaming UTF-8 multi-byte chunk buffering & U+FFFD flush on EOF" {
  // 1. Character '☕' (E2 98 95) split across chunks in read_string
  let chunks1 : Array[Bytes] = [
    Bytes::from_array([b'\x61', b'\xe2', b'\x98']),
    Bytes::from_array([b'\x95']),
  ]
  let idx1 = Ref(0)
  let sock1 = @Net.Socket::make(
    read=() => {
      if idx1.val < chunks1.length() {
        let c = chunks1[idx1.val]
        idx1.val += 1
        Success(Some(c))
      } else {
        Success(None)
      }
    },
    write=_ => Success(()),
    close=() => (),
  )
  assert_eq(parity_ok_net(sock1.read_string()), Some("a"))
  assert_eq(parity_ok_net(sock1.read_string()), Some("☕"))
  assert_eq(parity_ok_net(sock1.read_string()), None)

  // 2. Incomplete UTF-8 sequence at EOF flushes a single U+FFFD
  let chunks2 : Array[Bytes] = [Bytes::from_array([b'\x61', b'\xe2', b'\x98'])]
  let idx2 = Ref(0)
  let sock2 = @Net.Socket::make(
    read=() => {
      if idx2.val < chunks2.length() {
        let c = chunks2[idx2.val]
        idx2.val += 1
        Success(Some(c))
      } else {
        Success(None)
      }
    },
    write=_ => Success(()),
    close=() => (),
  )
  assert_eq(parity_ok_net(sock2.read_string()), Some("a"))
  assert_eq(parity_ok_net(sock2.read_string()), Some("\u{FFFD}"))
  assert_eq(parity_ok_net(sock2.read_string()), None)

  // 3. 4-byte emoji '😀' (F0 9F 98 80) split 1 byte per chunk + trailing incomplete byte in run_string
  let chunks3 : Array[Bytes] = [
    Bytes::from_array([b'\xf0']),
    Bytes::from_array([b'\x9f']),
    Bytes::from_array([b'\x98']),
    Bytes::from_array([b'\x80', b'\xe2']),
  ]
  let idx3 = Ref(0)
  let sock3 = @Net.Socket::make(
    read=() => {
      if idx3.val < chunks3.length() {
        let c = chunks3[idx3.val]
        idx3.val += 1
        Success(Some(c))
      } else {
        Success(None)
      }
    },
    write=_ => Success(()),
    close=() => (),
  )
  let seen : Array[String] = []
  let _ = parity_ok_net(
    sock3.run_string(s => {
      seen.push(s)
      Success(())
    }),
  )
  assert_eq(seen, ["😀", "\u{FFFD}"])
}
