///|
test "Wave4 NetAddress mac_address_from_input and unsafe variants" {
  let parsed = @Net.mac_address_from_input(
    @Net.MacAddressInput::Text("aa:bb:cc:dd:ee:ff"),
  )
  assert_eq(@Net.format_mac_address(parsed), "aa:bb:cc:dd:ee:ff")
  assert_eq(
    @Net.mac_address_from_input(@Net.MacAddressInput::Address(parsed)),
    parsed,
  )
  assert_eq(
    @Net.mac_address_from_input(
      @Net.MacAddressInput::Octets(0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff),
    ),
    parsed,
  )
  assert_eq(
    @Net.mac_address_from_input_unsafe(
      @Net.MacAddressInput::RawBytes(b"\xaa\xbb\xcc\xdd\xee\xff"),
    ),
    parsed,
  )
  let bad = try {
    let _ = @Net.mac_address_from_input(@Net.MacAddressInput::Text("not-a-mac"))
    false
  } catch {
    _ => true
  }
  assert_true(bad)
}

///|
test "Wave4 NetAddress ipv4_from_input, ipv6_from_input, and ip_from_input" {
  let v4 = @Net.ipv4_from_input(@Net.Ipv4AddressInput::Octets(10, 0, 0, 1))
  assert_eq(v4.to_string(), "10.0.0.1")
  assert_eq(
    @Net.ipv4_from_input(@Net.Ipv4AddressInput::RawBytes(b"\x0a\x00\x00\x01")),
    v4,
  )
  assert_eq(@Net.ipv4_from_input(@Net.Ipv4AddressInput::Address(v4)), v4)

  let v6 = @Net.ipv6_from_input(
    @Net.Ipv6AddressInput::Segments(0x2001, 0x0db8, 0, 0, 0, 0, 0, 1),
  )
  assert_eq(v6.to_string(), "2001:db8::1")
  assert_eq(
    @Net.ipv6_from_input(@Net.Ipv6AddressInput::Text("2001:db8::1")),
    v6,
  )
  assert_eq(@Net.ipv6_from_input(@Net.Ipv6AddressInput::Address(v6)), v6)

  assert_eq(
    @Net.ip_from_input(
      @Net.IpAddressInput::V4(@Net.Ipv4AddressInput::Text("10.0.0.1")),
    ),
    @Net.IpAddress::V4(v4),
  )
  assert_eq(
    @Net.ip_from_input_unsafe(@Net.IpAddressInput::Text("2001:db8::1")),
    @Net.IpAddress::V6(v6),
  )
  assert_eq(
    @Net.ip_from_input(@Net.IpAddressInput::RawBytes(b"\x0a\x00\x00\x01")),
    @Net.IpAddress::V4(v4),
  )
}

///|
test "Wave4 NetAddress scoped_ipv6_literal_from_input requires a zone" {
  let scoped = @Net.scoped_ipv6_literal_from_input(
    @Net.ScopedIpv6LiteralInput::Text("fe80::1%eth0"),
  )
  assert_eq(scoped.zone_id(), Some("eth0"))
  assert_eq(
    @Net.scoped_ipv6_literal_from_input(
      @Net.ScopedIpv6LiteralInput::Address(scoped),
    ),
    scoped,
  )
  let plain = @Net.ipv6_from_string("fe80::1")
  let rejected = try {
    let _ = @Net.scoped_ipv6_literal_from_input(
      @Net.ScopedIpv6LiteralInput::Address(plain),
    )
    false
  } catch {
    _ => true
  }
  assert_true(rejected)
}

///|
test "Wave4 NetAddress inet_address_from_input and socket_address_from_input" {
  let inet4 = @Net.inet_address_from_input(
    @Net.InetAddressInput::Parts(
      address=@Net.IpAddressInput::Text("127.0.0.1"),
      port=8080,
      scope_id=None,
    ),
  )
  assert_eq(inet4.to_string(), "127.0.0.1:8080")
  assert_eq(
    @Net.inet_address_from_input_unsafe(
      @Net.InetAddressInput::Text("127.0.0.1:8080"),
    ),
    inet4,
  )
  let inet6 = @Net.inet_address_from_input(
    @Net.InetAddressInput::Parts(
      address=@Net.IpAddressInput::Text("fe80::1"),
      port=443,
      scope_id=Some(2U),
    ),
  )
  assert_eq(inet6.to_string(), "[fe80::1%2]:443")

  let bad_scope_on_v4 = try {
    let _ = @Net.inet_address_from_input(
      @Net.InetAddressInput::Parts(
        address=@Net.IpAddressInput::Text("127.0.0.1"),
        port=80,
        scope_id=Some(1U),
      ),
    )
    false
  } catch {
    _ => true
  }
  assert_true(bad_scope_on_v4)

  let sock_unix = @Net.socket_address_from_input(
    @Net.NetSocketAddressInput::UnixPath("/tmp/app.sock"),
  )
  assert_eq(sock_unix.to_string(), "/tmp/app.sock")
  assert_eq(
    @Net.socket_address_from_input_unsafe(
      @Net.NetSocketAddressInput::Text("unix:///tmp/app.sock"),
    ),
    sock_unix,
  )
  let sock_inet = @Net.socket_address_from_input(
    @Net.NetSocketAddressInput::Inet(@Net.InetAddressInput::Address(inet4)),
  )
  assert_eq(sock_inet, @Net.NetSocketAddress::Inet(inet4))
}

///|
test "Wave4 NetAddress to_url normalizes schemes, omits default ports, rejects scoped IPv6" {
  let ip4 = @Net.ip_from_string("192.0.2.1")
  let ip6 = @Net.ip_from_string("2001:db8::1")
  assert_eq(@Net.to_url(@Net.UrlTarget::Ip(ip4)), "http://192.0.2.1/")
  assert_eq(
    @Net.to_url(@Net.UrlTarget::Ip(ip6), scheme="HTTPS"),
    "https://[2001:db8::1]/",
  )

  let http80 = @Net.inet_address_from_string("192.0.2.1:80")
  let https8443 = @Net.inet_address_from_string("[2001:db8::1]:8443")
  assert_eq(
    @Net.to_url(@Net.UrlTarget::Inet(http80), scheme="http"),
    "http://192.0.2.1/",
  )
  assert_eq(
    @Net.to_url(@Net.UrlTarget::Inet(https8443), scheme="https"),
    "https://[2001:db8::1]:8443/",
  )

  let scoped_inet = @Net.inet_address_from_string("[fe80::1%2]:8080")
  let rejected_scoped = try {
    let _ = @Net.to_url(@Net.UrlTarget::Inet(scoped_inet))
    false
  } catch {
    _ => true
  }
  assert_true(rejected_scoped)

  let rejected_scheme = try {
    let _ = @Net.to_url(@Net.UrlTarget::Ip(ip4), scheme="http:")
    false
  } catch {
    _ => true
  }
  assert_true(rejected_scheme)
}

///|
test "Wave4 Host domain_name_from_input, host_from_input, host_port_from_input" {
  let dom = @Net.domain_name_from_input(
    @Net.DomainNameInput::Text("Example.COM"),
  )
  assert_eq(dom.to_string(), "example.com")
  assert_eq(
    @Net.domain_name_from_input_unsafe(@Net.DomainNameInput::Domain(dom)),
    dom,
  )

  let h_dom = @Net.host_from_input(@Net.HostInput::Text("example.com"))
  let h_ip = @Net.host_from_input_unsafe(
    @Net.HostInput::Ip(@Net.IpAddressInput::Text("127.0.0.1")),
  )
  assert_true(h_dom.is_domain())
  assert_true(h_ip.is_ip())

  let hp = @Net.host_port_from_input(
    @Net.HostPortInput::Parts(host=@Net.HostInput::Host(h_dom), port=443),
  )
  assert_eq(hp.to_string(), "example.com:443")
  assert_eq(
    @Net.host_port_from_input_unsafe(
      @Net.HostPortInput::Text("example.com:443"),
    ),
    hp,
  )
}

///|
test "Wave4 IpInterface from_input family and require_prefix enforcement" {
  let i4 = @Net.IpInterface::ipv4_from_input(
    @Net.Ipv4InterfaceInput::Parts(
      address=@Net.Ipv4AddressInput::Text("192.168.1.10"),
      prefix_length=24,
    ),
  )
  assert_eq(i4.to_string(), "192.168.1.10/24")
  let i6 = @Net.IpInterface::ipv6_from_input(
    @Net.Ipv6InterfaceInput::Text("2001:db8::42/64"),
  )
  assert_eq(i6.to_string(), "2001:db8::42/64")

  let unified = @Net.IpInterface::from_input_unsafe(
    @Net.IpInterfaceInput::Parts(
      address=@Net.IpAddressInput::Text("10.1.2.3"),
      prefix_length=16,
    ),
  )
  assert_eq(unified.network().to_string(), "10.1.0.0/16")

  let missing_prefix = try {
    let _ = @Net.IpInterface::from_input(
      @Net.IpInterfaceInput::Text("10.1.2.3"),
      require_prefix=true,
    )
    false
  } catch {
    _ => true
  }
  assert_true(missing_prefix)
}

///|
test "Wave4 IpNetwork from_input family and Dns name_server_from_input" {
  let n4 = @Net.IpNetwork::ipv4_from_input(
    @Net.Ipv4NetworkInput::Parts(
      address=@Net.Ipv4AddressInput::Text("10.0.0.0"),
      prefix_length=8,
    ),
  )
  assert_eq(n4.to_string(), "10.0.0.0/8")
  let n6 = @Net.IpNetwork::ipv6_from_input(
    @Net.Ipv6NetworkInput::Text("2001:db8::/32"),
  )
  assert_eq(n6.to_string(), "2001:db8::/32")
  assert_eq(
    @Net.IpNetwork::from_input_unsafe(@Net.IpNetworkInput::Text("10.0.0.0/8")),
    @Net.IpNetwork::V4(n4),
  )

  let host_bits_rejected = try {
    let _ = @Net.IpNetwork::from_input(
      @Net.IpNetworkInput::Parts(
        address=@Net.IpAddressInput::Text("10.0.0.1"),
        prefix_length=24,
      ),
    )
    false
  } catch {
    _ => true
  }
  assert_true(host_bits_rejected)

  let ns_text = @Net.name_server_from_input(
    @Net.NameServerInput::Text("1.1.1.1"),
  )
  assert_eq(ns_text.to_string(), "1.1.1.1:53")
  let ns_ip = @Net.name_server_from_input(
    @Net.NameServerInput::Ip(@Net.IpAddressInput::Text("8.8.8.8")),
  )
  assert_eq(ns_ip.to_string(), "8.8.8.8:53")
  let ns_inet = @Net.name_server_from_input(
    @Net.NameServerInput::Inet(
      @Net.InetAddressInput::Text("[2606:4700:4700::1111]:5353"),
    ),
  )
  assert_eq(ns_inet.to_string(), "[2606:4700:4700::1111]:5353")
  assert_eq(
    @Net.name_server_from_input(@Net.NameServerInput::Server(ns_inet)),
    ns_inet,
  )
}
