// Replays the Effect Net oracle (scripts/oracle/suites/net.mjs): NetAddress,
// Host, IpNetwork, IpInterface and Dns parsing / formatting, the static DNS
// resolver, and the Socket / DatagramSocket / SocketServer error messages.

///|
fn onet_str(j : Json?) -> String raise {
  guard j is Some(String(s)) else { fail("net oracle: expected string") }
  s
}

///|
fn onet_int(j : Json?) -> Int32 raise {
  guard j is Some(Number(n, ..)) else { fail("net oracle: expected number") }
  n.to_int()
}

///|
fn onet_num(j : Json?) -> Double raise {
  guard j is Some(Number(n, ..)) else { fail("net oracle: expected number") }
  n
}

///|
fn onet_err(e : @Net.NetAddressError) -> Json {
  { "err": Json::string(e.message()) }
}

///|
fn onet_bool(b : Bool) -> Json {
  Json::boolean(b)
}

///|
fn onet_ints(xs : Array[Int32]) -> Json {
  Json::array(xs.map(x => Json::number(x.to_double())))
}

///|
fn onet_ip_view(ip : @Net.IpAddress) -> Json {
  let o : Map[String, Json] = {
    "fmt": Json::string(@Net.format_ip(ip)),
    "family": Json::string(ip.family().to_string()),
    "width": Json::number(ip.width().to_double()),
    "urlHost": Json::string(@Net.format_url_host(ip)),
    "canonical": Json::string(@Net.format_ip(ip.to_canonical())),
    "loopback": onet_bool(ip.is_loopback()),
    "multicast": onet_bool(ip.is_multicast()),
    "linkLocal": onet_bool(ip.is_link_local()),
    "unspecified": onet_bool(ip.is_unspecified()),
    "unicast": onet_bool(ip.is_unicast()),
    "reverse": Json::string(@Net.reverse_name(ip).as_string()),
  }
  match ip {
    V4(v4) => {
      let (a, b, c, d) = v4.octets()
      o["octets"] = onet_ints([a.to_int(), b.to_int(), c.to_int(), d.to_int()])
      o["broadcast"] = onet_bool(v4.is_broadcast())
      o["private"] = onet_bool(v4.is_private())
      o["mapped"] = Json::string(v4.to_ipv4_mapped().to_string())
    }
    V6(v6) => {
      o["segments"] = onet_ints(v6.to_segments())
      o["uniqueLocal"] = onet_bool(v6.is_unique_local())
      o["ipv4Mapped"] = onet_bool(v6.is_ipv4_mapped())
      o["fromMapped"] = match v6.from_ipv4_mapped() {
        Some(m) => Json::string(m.to_string())
        None => Json::null()
      }
    }
  }
  Json::object(o)
}

///|
fn onet_mac_view(m : @Net.MacAddress) -> Json {
  {
    "fmt": Json::string(@Net.format_mac_address(m)),
    "octets": onet_ints(m.octets().map(b => b.to_int())),
    "broadcast": onet_bool(m.is_broadcast()),
    "multicast": onet_bool(m.is_multicast()),
    "unicast": onet_bool(m.is_unicast()),
    "local": onet_bool(m.is_locally_administered()),
    "universal": onet_bool(m.is_universally_administered()),
  }
}

///|
fn onet_url(addr : @Net.NetSocketAddress, scheme : String) -> Json {
  Json::string(@Net.format_url(addr, scheme~)) catch {
    e => onet_err(e)
  }
}

///|
fn onet_inet_view(i : @Net.InetAddress) -> Json {
  let o : Map[String, Json] = {
    "fmt": Json::string(@Net.format_inet(i)),
    "host": Json::string(i.format_host()),
    "family": Json::string(i.family().to_string()),
    "port": Json::number(i.port().to_double()),
    "socket": Json::string(@Net.format_socket_address(Inet(i))),
  }
  if i is V6(v6) {
    o["scopeId"] = Json::number(v6.scope_id.to_double())
  }
  o["url"] = onet_url(Inet(i), "http")
  o["wsUrl"] = onet_url(Inet(i), "ws")
  o["canonical"] = Json::string(@Net.format_inet(i.to_canonical()))
  Json::object(o)
}

///|
fn onet_domain_view(d : @Net.DomainName) -> Json {
  {
    "name": Json::string(d.as_string()),
    "fq": onet_bool(d.is_fully_qualified()),
    "toFq": Json::string(d.to_fully_qualified().as_string()),
    "toRel": Json::string(d.to_relative().as_string()),
  }
}

///|
fn onet_host_view(h : @Net.Host) -> Json {
  let kind = match h {
    Domain(_) => "domain"
    Ip(V6(v6)) if v6.zone_id() is Some(_) => "scoped"
    Ip(_) => "ip"
  }
  { "fmt": Json::string(h.format()), "kind": Json::string(kind) }
}

///|
let onet_probes : Array[String] = [
  "10.0.0.0", "10.255.255.255", "11.0.0.0", "192.168.1.77", "0.0.0.0", "255.255.255.255",
  "::", "::1", "2001:db8::1", "2001:db8:ffff::1", "fe80::1",
]

///|
fn onet_net_view(n : @Net.IpNetwork) -> Json raise {
  let contains : Array[Json] = []
  for p in onet_probes {
    contains.push(onet_bool(n.contains(@Net.IpAddress::parse(p))))
  }
  {
    "fmt": Json::string(n.format()),
    "first": Json::string(@Net.format_ip(n.network_address())),
    "last": Json::string(@Net.format_ip(n.broadcast_address())),
    "count": Json::string(n.size().to_string()),
    "prefix": Json::number(n.prefix_length().to_double()),
    "contains": Json::array(contains),
  }
}

///|
fn onet_iface_view(i : @Net.IpInterface) -> Json {
  {
    "fmt": Json::string(i.format()),
    "address": Json::string(@Net.format_ip(i.address())),
    "prefix": Json::number(i.prefix_length().to_double()),
    "network": Json::string(i.network().format()),
  }
}

///|
fn onet_domain(s : String) -> @Net.DomainName raise {
  @Net.DomainName::from_string(s)
}

///|
fn onet_secs(j : Json?) -> @Concurrent.Duration raise {
  @Concurrent.Duration::from_nanos((onet_num(j) * 1.0e9).to_int64())
}

///|
/// Builds the record the Effect side passes to Dns.makeRecord.
fn onet_record(type_ : String, f : Map[String, Json]) -> @Net.DnsRecord raise {
  match type_ {
    "A" => A(@Net.Ipv4Address::parse(onet_str(f.get("address"))))
    "AAAA" => AAAA(@Net.Ipv6Address::parse(onet_str(f.get("address"))))
    "CNAME" => CNAME(target=onet_domain(onet_str(f.get("target"))))
    "MX" =>
      MX(
        priority=onet_int(f.get("priority")),
        exchange=onet_domain(onet_str(f.get("exchange"))),
      )
    "TXT" => {
      guard f.get("chunks") is Some(Array(cs)) else {
        fail("net oracle: chunks")
      }
      TXT(chunks=cs.map(c => if c is String(s) { s } else { "" }))
    }
    "SRV" =>
      SRV(
        priority=onet_int(f.get("priority")),
        weight=onet_int(f.get("weight")),
        port=onet_int(f.get("port")),
        target=onet_domain(onet_str(f.get("target"))),
      )
    "NS" => NS(host=onet_domain(onet_str(f.get("host"))))
    "PTR" => PTR(host=onet_str(f.get("host")))
    "SOA" =>
      SOA(
        primary=onet_domain(onet_str(f.get("primary"))),
        admin=onet_str(f.get("admin")),
        serial=onet_num(f.get("serial")).to_uint(),
        refresh=onet_secs(f.get("refresh")),
        retry=onet_secs(f.get("retry")),
        expire=onet_secs(f.get("expire")),
        minimum=onet_secs(f.get("minimum")),
      )
    "CAA" =>
      CAA(
        critical=f.get("critical") is Some(True),
        tag=onet_str(f.get("tag")),
        value=onet_str(f.get("value")),
      )
    "NAPTR" =>
      NAPTR(
        order=onet_int(f.get("order")),
        preference=onet_int(f.get("preference")),
        flags=onet_str(f.get("flags")),
        service=onet_str(f.get("service")),
        regexp=onet_str(f.get("regexp")),
        replacement=onet_domain(onet_str(f.get("replacement"))),
      )
    "TLSA" => {
      guard f.get("data") is Some(Array(bs)) else { fail("net oracle: data") }
      TLSA(
        cert_usage=onet_int(f.get("certUsage")),
        selector=onet_int(f.get("selector")),
        matching_type=onet_int(f.get("matchingType")),
        data=Bytes::from_array(
          bs.map(b => {
            if b is Number(n, ..) {
              n.to_int().to_byte()
            } else {
              b'\x00'
            }
          }),
        ),
      )
    }
    _ => fail("net oracle: record type \{type_}")
  }
}

///|
fn onet_dns_reason(s : String) -> @Net.DnsErrorReason raise {
  match s {
    "NotFound" => NotFound
    "Timeout" => Timeout
    "Temporary" => Temporary
    "Refused" => Refused
    "ServerFailure" => ServerFailure
    "BadName" => BadName
    "InvalidResponse" => InvalidResponse
    "Unsupported" => Unsupported
    "Unknown" => Unknown
    _ => fail("net oracle: reason \{s}")
  }
}

///|
fn onet_socket_error_view(e : @Net.SocketError) -> Json {
  let reason = match e {
    OpenError(_) => "SocketOpenError"
    ReadError(_) => "SocketReadError"
    WriteError(_) => "SocketWriteError"
    CloseError(..) => "SocketCloseError"
    UpgradeError(_) => "SocketUpgradeError"
    UnsupportedError(_) => "SocketUnsupportedError"
  }
  {
    "message": Json::string(e.message()),
    "tag": Json::string("SocketError"),
    "reason": Json::string(reason),
  }
}

///|
/// Runs f, turning a NetAddressError into Effect's {"err": message} shape.
fn onet_try(f : () -> Json raise) -> Json raise {
  f() catch {
    @Net.NetAddressError::InvalidAddress(message~, ..) =>
      { "err": Json::string(message) }
    e => raise e
  }
}

///|
fn onet_nums(j : Json?) -> Array[Int32] raise {
  guard j is Some(Array(o)) else { fail("net oracle: numbers") }
  o.map(x => if x is Number(v, ..) { v.to_int() } else { 0 })
}

///|
fn onet_run(op : String, input : Json) -> Json raise {
  guard input is Object(m) else {
    if op == "recordTypes" {
      return Json::array(
        @Net.record_types().map(t => Json::string(t.to_string())),
      )
    }
    fail("net oracle: bad input")
  }
  match op {
    "ip" =>
      onet_try(() => {
        let s = onet_str(m.get("s"))
        let parsed = match onet_str(m.get("fn")) {
          "ipv4" => @Net.IpAddress::V4(@Net.Ipv4Address::parse(s))
          "ipv6" => @Net.IpAddress::V6(@Net.Ipv6Address::parse(s))
          _ => @Net.IpAddress::parse(s)
        }
        onet_ip_view(parsed)
      })
    "octets" =>
      onet_try(() => {
        let n = onet_nums(m.get("o"))
        onet_ip_view(V4(@Net.Ipv4Address::from_octets(n[0], n[1], n[2], n[3])))
      })
    "segments" =>
      onet_try(() => {
        let n = onet_nums(m.get("s"))
        onet_ip_view(
          V6(
            @Net.Ipv6Address::from_segments(
              n[0],
              n[1],
              n[2],
              n[3],
              n[4],
              n[5],
              n[6],
              n[7],
            ),
          ),
        )
      })
    "mac" =>
      onet_try(() => onet_mac_view(@Net.MacAddress::parse(onet_str(m.get("s")))))
    "inet" =>
      onet_try(() => {
        onet_inet_view(@Net.InetAddress::parse(onet_str(m.get("s"))))
      })
    "inetIp" =>
      onet_try(() => {
        onet_inet_view(
          @Net.inet_address_from_ip_string(
            onet_str(m.get("ip")),
            onet_int(m.get("port")),
          ),
        )
      })
    "inetHost" =>
      onet_try(() => {
        onet_inet_view(
          @Net.inet_address_from_host_string(
            onet_str(m.get("host")),
            onet_int(m.get("port")),
          ),
        )
      })
    "urlHostString" =>
      Json::string(@Net.format_url_host_string(onet_str(m.get("s"))))
    "unix" => {
      let u = @Net.unix_path_address(onet_str(m.get("p")))
      {
        "fmt": Json::string(@Net.format_unix_path(u)),
        "socket": Json::string(@Net.format_socket_address(Unix(u))),
        "url": onet_url(Unix(u), "http"),
      }
    }
    "scoped" =>
      onet_try(() => {
        Json::string(
          @Net.scoped_ipv6_literal_from_string(onet_str(m.get("s"))).to_string(),
        )
      })
    "domain" =>
      onet_try(() => {
        onet_domain_view(@Net.DomainName::from_string(onet_str(m.get("s"))))
      })
    "host" =>
      onet_try(() => {
        onet_host_view(@Net.Host::from_string(onet_str(m.get("s"))))
      })
    "hostPort" =>
      onet_try(() => {
        let hp = @Net.HostPort::from_string(onet_str(m.get("s")))
        {
          "fmt": Json::string(hp.format()),
          "port": Json::number(hp.port.to_double()),
          "host": Json::string(hp.host.format()),
        }
      })
    "hostsFile" => {
      let table = @Net.parse_hosts_file(onet_str(m.get("text")))
      let out : Array[Json] = []
      for name, ips in table {
        out.push(
          Json::array([
            Json::string(name.as_string()),
            Json::array(ips.map(ip => Json::string(@Net.format_ip(ip)))),
          ]),
        )
      }
      Json::array(out)
    }
    "network" =>
      onet_try(() => {
        onet_net_view(@Net.IpNetwork::from_string(onet_str(m.get("s"))))
      })
    "networkPair" => {
      let a = @Net.IpNetwork::from_string(onet_str(m.get("a")))
      let b = @Net.IpNetwork::from_string(onet_str(m.get("b")))
      {
        "containsNetwork": onet_bool(a.contains_network(b)),
        "overlaps": onet_bool(a.overlaps(b)),
      }
    }
    "iface" =>
      onet_try(() => {
        onet_iface_view(
          @Net.IpInterface::from_string(
            onet_str(m.get("s")),
            require_prefix=m.get("required") is Some(True),
          ),
        )
      })
    "record" =>
      onet_try(() => {
        guard m.get("fields") is Some(Object(f)) else {
          fail("net oracle: fields")
        }
        let record = onet_record(onet_str(m.get("type")), f)
        Json::string(@Net.format_record(@Net.make_record(record)))
      })
    "nameServer" =>
      onet_try(() => {
        Json::string(
          @Net.name_server_from_string(onet_str(m.get("s"))).to_string(),
        )
      })
    "dnsError" => {
      let record_type = match m.get("recordType") {
        Some(String(t)) => @Net.DnsRecordType::from_string(t)
        _ => None
      }
      let e : @Net.DnsError = DnsError(
        reason=onet_dns_reason(onet_str(m.get("reason"))),
        method_name=onet_str(m.get("method")),
        hostname=onet_str(m.get("hostname")),
        record_type~,
        detail="",
      )
      {
        "message": Json::string(e.message()),
        "isTemporary": onet_bool(e.is_temporary()),
        "tag": Json::string("DnsError"),
      }
    }
    "socketError" => {
      let e : @Net.SocketError = match onet_str(m.get("k")) {
        "read" => ReadError("boom")
        "write" => WriteError("boom")
        "open" | "openTimeout" => OpenError("boom")
        "upgrade" => UpgradeError("boom")
        "upgradeUnsupported" => UpgradeError("")
        "close" => CloseError(code=1006, reason="")
        _ => CloseError(code=4000, reason="bye")
      }
      onet_socket_error_view(e)
    }
    "datagramError" => {
      let k = onet_str(m.get("k"))
      let e : @Net.DatagramSocketError = match k {
        "open" => DatagramOpenError("boom")
        "read" => DatagramReadError("boom")
        "write" => DatagramWriteError("boom")
        "closed" => DatagramClosedError("boom")
        _ => DatagramUnsupportedError("browser does not support multicast")
      }
      let reason = match e {
        DatagramOpenError(_) => "DatagramSocketOpenError"
        DatagramReadError(_) => "DatagramSocketReadError"
        DatagramWriteError(_) => "DatagramSocketWriteError"
        DatagramClosedError(_) => "DatagramSocketClosedError"
        DatagramUnsupportedError(_) => "DatagramSocketUnsupportedError"
      }
      let o : Map[String, Json] = {
        "tag": Json::string("DatagramSocketError"),
        "reason": Json::string(reason),
      }
      if k == "unsupported" {
        o["message"] = Json::string(e.message())
      }
      Json::object(o)
    }
    "serverError" => {
      let e : @Net.SocketServerError = if onet_str(m.get("k")) == "open" {
        ServerOpenError("boom")
      } else {
        ServerUnknownError("boom")
      }
      let reason = match e {
        ServerOpenError(_) => "SocketServerOpenError"
        ServerUnknownError(_) => "SocketServerUnknownError"
      }
      {
        "message": Json::string(e.message()),
        "tag": Json::string("SocketServerError"),
        "reason": Json::string(reason),
      }
    }
    _ => fail("net oracle: unknown op \{op}")
  }
}

///|
async fn onet_static(input : Json) -> Json {
  guard input is Object(m) &&
    m.get("zone") is Some(Object(zone)) &&
    m.get("queries") is Some(Array(queries)) else {
    fail("net oracle: static")
  }
  let hosts : Array[(String, ArrayView[String])] = []
  if zone.get("hosts") is Some(Object(hs)) {
    for name, ips in hs {
      guard ips is Array(xs) else { continue }
      hosts.push((name, xs.map(x => if x is String(s) { s } else { "" })[:]))
    }
  }
  let records : Array[(String, ArrayView[@Net.DnsRecord])] = []
  if zone.get("records") is Some(Object(rs)) {
    for name, recs in rs {
      guard recs is Array(xs) else { continue }
      let out : Array[@Net.DnsRecord] = []
      for x in xs {
        guard x is Array([String(t), Object(f)]) else { continue }
        out.push(onet_record(t, f))
      }
      records.push((name, out[:]))
    }
  }
  let dns = @Net.DnsResolver::make_static(hosts~, records~) catch {
    @Net.NetAddressError::InvalidAddress(message~, ..) =>
      return { "err": Json::string(message) }
  }
  let results : Array[Json] = []
  for q in queries {
    guard q is Array(parts) &&
      parts[0] is String(meth) &&
      parts[1] is String(arg) else {
      fail("net oracle: query")
    }
    let extra = if parts.length() > 2 && parts[2] is String(x) {
      Some(x)
    } else {
      None
    }
    let out : @Concurrent.Outcome[Array[String], @Net.DnsError] = match meth {
      "lookup" => {
        let family : @Net.IpFamily? = match extra {
          Some("IPv4") => Some(IPv4)
          Some("IPv6") => Some(IPv6)
          _ => None
        }
        dns.lookup(arg, family?).map(ips => ips.map(@Net.format_ip))
      }
      "resolve" =>
        dns
        .resolve(arg, @Net.DnsRecordType::from_string(extra.unwrap()).unwrap())
        .map(rs => rs.map(@Net.format_record))
      _ =>
        match (Some(@Net.IpAddress::parse(arg)) catch { _ => None }) {
          Some(ip) => dns.reverse(ip).map(ds => ds.map(d => d.as_string()))
          None =>
            Failure(
              DnsError(
                reason=BadName,
                method_name="reverse",
                hostname=arg,
                record_type=None,
                detail="",
              ),
            )
        }
    }
    results.push(
      match out {
        Success(xs) => { "ok": Json::array(xs.map(Json::string)) }
        Failure(DnsError(reason~, ..) as e) =>
          {
            "err": Json::string(e.message()),
            "reason": Json::string(reason.to_string()),
          }
        _ => { "interrupted": true }
      },
    )
  }
  { "results": Json::array(results) }
}

///|
async test "oracle: Net parsing, formatting and DNS match Effect" {
  let fixture = @json.parse(oracle_net_fixture)
  guard fixture is Object(f) && f.get("cases") is Some(Array(cases)) else {
    fail("net oracle: bad fixture")
  }
  // The harness runner is synchronous, so the async static-resolver cases run first.
  let outs : Map[String, Json] = Map([])
  for c in cases {
    guard c is Object(cc) &&
      cc.get("op") is Some(String("static")) &&
      cc.get("in") is Some(input) else {
      continue
    }
    outs[input.stringify()] = onet_static(input)
  }
  oracle_check("net", oracle_net_fixture, oracle_net_allowlist, (op, input) => {
    if op == "static" {
      outs.get(input.stringify()).unwrap_or(Json::null())
    } else {
      onet_run(op, input)
    }
  })
}
