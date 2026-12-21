// Net: Effect 4.2.0's pure net modules. NetAddress (IPv4/IPv6/MAC parsing,
// formatting and classification, InetAddress / socket address parsing and URL
// formatting), Host (domain names with IDNA, host / host:port parsing, hosts
// files), IpNetwork and IpInterface (CIDR parsing, ranges, containment), Dns
// (record validation and presentation format, reverse names, name servers,
// DnsError messages, the static resolver) and the error messages of
// Socket / DatagramSocket / SocketServer. The MoonBit side replays the cases in
// Net/oracle_net_test.mbt.

export const suite = {
  name: "net",
  pkg: "Net",
  async cases({ load }) {
    const Effect = await load("Effect")
    const Result = await load("Result")
    const Duration = await load("Duration")
    const NA = await load("net/NetAddress")
    const Host = await load("net/Host")
    const IpNetwork = await load("net/IpNetwork")
    const IpInterface = await load("net/IpInterface")
    const Dns = await load("net/Dns")
    const Socket = await load("socket/Socket")
    const DatagramSocket = await load("socket/DatagramSocket")
    const SocketServer = await load("socket/SocketServer")
    const out = []
    const add = (id, op, input, output) => out.push({ id, op, in: input, out: output })
    const res = (r, f) => (Result.isSuccess(r) ? f(r.success) : { err: r.failure.message })

    // ---- IP addresses -----------------------------------------------------------
    const ipView = (a) => {
      const v4 = NA.isIpv4Address(a)
      const o = {
        fmt: NA.formatIp(a),
        family: NA.familyOf(a),
        width: NA.width(a),
        urlHost: NA.formatUrlHost(a),
        canonical: NA.formatIp(NA.toCanonical(a)),
        loopback: NA.isLoopback(a),
        multicast: NA.isMulticast(a),
        linkLocal: NA.isLinkLocal(a),
        unspecified: NA.isUnspecified(a),
        unicast: NA.isUnicast(a),
        reverse: Dns.reverseName(a)
      }
      if (v4) {
        o.octets = [...NA.ipv4ToOctets(a)]
        o.broadcast = NA.isBroadcast(a)
        o.private = NA.isPrivate(a)
        o.mapped = NA.formatIp(NA.toIpv4Mapped(a))
      } else {
        o.segments = [...NA.ipv6ToSegments(a)]
        o.uniqueLocal = NA.isUniqueLocal(a)
        o.ipv4Mapped = NA.isIpv4Mapped(a)
        const m = NA.fromIpv4Mapped(a)
        o.fromMapped = m._tag === "Some" ? NA.formatIp(m.value) : null
      }
      return o
    }
    const ipInputs = [
      "0.0.0.0", "127.0.0.1", "127.255.255.254", "10.1.2.3", "172.16.0.1", "172.32.0.1", "192.168.255.255", "169.254.1.1",
      "100.64.0.1", "224.0.0.251", "239.255.255.255", "255.255.255.255", "8.8.8.8", "192.0.2.1", "1.2.3.4",
      "01.2.3.4", "1.2.3", "1.2.3.4.5", "256.1.1.1", "1..2.3", " 1.2.3.4", "1.2.3.4 ", "0x1.2.3.4", "1.2.3.-4", "", "a.b.c.d", "1.2.3.4/8",
      "::", "::1", "::2", "1::", "fe80::1", "fe80::1%eth0", "fe80::1%25eth0", "fc00::1", "fd12:3456:789a:1::1", "ff02::1", "ff05::2",
      "2001:db8::1", "2001:DB8:0:0:0:0:0:1", "2001:db8:0:0:1:0:0:1", "2001:0db8:0000:0000:0000:ff00:0042:8329",
      "1:2:3:4:5:6:7:8", "1:2:3:4:5:6:7::", "::2:3:4:5:6:7:8", "1:0:0:2:0:0:0:3", "0:0:1:0:0:1:0:0",
      "::ffff:1.2.3.4", "::ffff:127.0.0.1", "::ffff:0102:0304", "::1.2.3.4", "64:ff9b::1.2.3.4", "::ffff:1.2.3", "::ffff:256.0.0.1",
      "1:2:3:4:5:6:7:8:9", "1:2:3:4:5:6:7", ":::", "1:::2", "1::2::3", "12345::", "g::1", ":1:2:3:4:5:6:7", "1:2:3:4:5:6:7:", "[::1]",
      "::ffff:0:1.2.3.4", "2001:db8::0:1", "0:0:0:0:0:0:0:0", "abcd:ef01:2345:6789:abcd:ef01:2345:6789", "1.2.3.4:80",
      "169.254.0.0", "169.254.255.255", "172.31.255.255", "192.168.0.0", "127.0.0.0", "224.0.0.0", "240.0.0.1", "0.255.255.255",
      "fe80::", "febf:ffff:ffff:ffff:ffff:ffff:ffff:ffff", "fec0::1", "fc00::", "fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff",
      "ff00::", "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", "::ffff:0.0.0.0", "::ffff:255.255.255.255", "0:0:0:0:0:ffff:c0a8:101",
      "1:0:0:0:1:0:0:0", "0:0:1:0:0:0:1:0"
    ]
    for (const s of ipInputs) {
      add("ip/" + s, "ip", { fn: "ip", s }, res(NA.ipFromString(s), ipView))
    }
    for (const s of ["1.2.3.4", "::1", "01.0.0.0", "1:2:3:4:5:6:7:8", "300.1.1.1", ""]) {
      add("ipv4/" + s, "ip", { fn: "ipv4", s }, res(NA.ipv4FromString(s), ipView))
      add("ipv6/" + s, "ip", { fn: "ipv6", s }, res(NA.ipv6FromString(s), ipView))
    }
    // numeric constructors
    for (const o of [[1, 2, 3, 4], [255, 255, 255, 255], [256, 0, 0, 0], [-1, 0, 0, 0], [1.5, 0, 0, 0]]) {
      out.push({ id: "octets/" + o.join(","), op: "octets", in: { o }, out: res(NA.ipv4FromOctets(o), ipView), tags: [Number.isInteger(o[0]) ? null : "int-args"] })
    }
    for (const s of [[0, 0, 0, 0, 0, 0, 0, 1], [0x2001, 0xdb8, 0, 0, 0, 0, 0, 1], [0x10000, 0, 0, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 0xffff, 0x0102, 0x0304], [0, 0, 0, 0, 0, 0, 0, 0], [0xffff, 0xffff, 0xffff, 0xffff, 0xffff, 0xffff, 0xffff, 0xffff], [-1, 0, 0, 0, 0, 0, 0, 0]]) {
      add("segments/" + s.join(","), "segments", { s }, res(NA.ipv6FromSegments(s), ipView))
    }

    // ---- MAC addresses ----------------------------------------------------------
    const macView = (m) => ({
      fmt: NA.formatMacAddress(m),
      octets: [...NA.macAddressToOctets(m)],
      broadcast: NA.isMacBroadcast(m),
      multicast: NA.isMacMulticast(m),
      unicast: NA.isMacUnicast(m),
      local: NA.isMacLocallyAdministered(m),
      universal: NA.isMacUniversallyAdministered(m)
    })
    for (const s of ["00:11:22:33:44:55", "00-11-22-33-44-55", "0011.2233.4455", "AA:BB:CC:DD:EE:FF", "ff:ff:ff:ff:ff:ff", "01:00:5e:00:00:fb", "02:00:00:00:00:01",
      "0:1:2:3:4:5", "00:11:22:33:44", "00:11:22:33:44:55:66", "00:11-22:33:44:55", "gg:11:22:33:44:55", "001122334455", "", "00:11:22:33:44:5", "00:00:00:00:00:00", "03:00:00:00:00:01", "ffff.ffff.ffff", "aabb.ccdd.eeff", "0011.2233.445", "00:11:22:33:44:55 "]) {
      add("mac/" + s, "mac", { s }, res(NA.macAddressFromString(s), macView))
    }

    // ---- Inet / socket addresses ----------------------------------------------
    const inetView = (i) => {
      const o = { fmt: NA.formatInet(i), host: NA.formatHost(i), family: NA.familyOf(i), port: i.port, socket: NA.formatSocketAddress(i) }
      if (NA.isInetAddressV6(i)) o.scopeId = i.scopeId
      const u = NA.formatUrl(i)
      o.url = Result.isSuccess(u) ? u.success : { err: u.failure.message }
      const u2 = NA.formatUrl(i, "ws")
      o.wsUrl = Result.isSuccess(u2) ? u2.success : { err: u2.failure.message }
      o.canonical = NA.formatInet(NA.toCanonical(i))
      return o
    }
    for (const s of ["1.2.3.4:80", "127.0.0.1:0", "1.2.3.4:65535", "1.2.3.4:65536", "1.2.3.4:080", "1.2.3.4:", "1.2.3.4", "[::1]:443", "[::1]:8080",
      "[fe80::1%3]:80", "[fe80::1%0]:80", "[fe80::1%eth0]:80", "[fe80::1%4294967295]:1", "[fe80::1%4294967296]:1", "[1.2.3.4]:80", "::1:80", "[::1]80",
      "[::1]", "[::ffff:1.2.3.4]:80", "host:80", "[::1]:-1", "[::1]:1:2", ":80", "[]:80", "[::]:0", "[::]:65535", "[::ffff:192.0.2.128]:443", "0.0.0.0:0", "255.255.255.255:65535"]) {
      add("inet/" + s, "inet", { s }, res(NA.inetAddressFromString(s), inetView))
    }
    for (const [ip, port] of [["1.2.3.4", 80], ["::1", 443], ["fe80::1", 1], ["1.2.3.4", 70000], ["1.2.3.4", -1], ["x", 1]]) {
      add("inetIp/" + ip + "/" + port, "inetIp", { ip, port }, res(NA.inetAddressFromIpString(ip, port), inetView))
    }
    for (const [host, port] of [["1.2.3.4", 80], ["::1", 443], ["fe80::1%7", 1], ["[::1]", 2], ["fe80::1%eth0", 1]]) {
      add("inetHost/" + host + "/" + port, "inetHost", { host, port }, res(NA.inetAddressFromHostString(host, port), inetView))
    }
    for (const s of ["example.com", "1.2.3.4", "::1", "[::1]", "fe80::1"]) {
      add("urlHostString/" + s, "urlHostString", { s }, NA.formatUrlHostString(s))
    }
    for (const p of ["/tmp/sock", "relative.sock", ""]) {
      const u = NA.unixPathAddress(p)
      add("unix/" + p, "unix", { p }, { fmt: NA.formatUnixPath(u), socket: NA.formatSocketAddress(u), url: Result.getOrThrow(NA.formatUrl(u)) })
    }
    for (const s of ["fe80::1%eth0", "fe80::1%25eth0", "fe80::1", "fe80::1%", "1.2.3.4%eth0", "fe80::1%eth0%1", "fe80::1%a b"]) {
      add("scoped/" + s, "scoped", { s }, res(NA.scopedIpv6LiteralFromString(s), (v) => v))
    }

    // ---- Hosts ------------------------------------------------------------------
    const domView = (d) => ({ name: d, fq: Host.isFullyQualified(d), toFq: Host.toFullyQualified(d), toRel: Host.toRelative(d) })
    const domains = ["example.com", "Example.COM", "example.com.", "localhost", "a", ".", "", "a..b", "-a.com", "a-.com", "a_b.com", "xn--bcher-kva.de", "bücher.de",
      "München.example", "例え.テスト", "a".repeat(63) + ".com", "a".repeat(64) + ".com", ("a".repeat(63) + ".").repeat(3) + "a".repeat(61), ("a".repeat(63) + ".").repeat(3) + "a".repeat(62),
      "1.2.3.4", "123", "a.123", "under_score", "sp ace.com", "a.b.c.d.e.f", "*.example.com", "ex%ample.com", "ex:ample", "BÜCHER.DE", ".example.com", "example.com..", "a-b.c-d", "a--b.com", "example.123"]
    for (const s of domains) add("domain/" + s, "domain", { s }, res(Host.domainNameFromString(s), domView))
    const hostView = (h) => ({ fmt: Host.formatHost(h), kind: typeof h === "string" ? (h.includes("%") ? "scoped" : "domain") : "ip" })
    for (const s of ["example.com", "1.2.3.4", "::1", "fe80::1%eth0", "1.2.3", "999.1.1.1", "1.2.3.4.5", "[::1]", "bücher.de", "", "a:b"]) {
      add("host/" + s, "host", { s }, res(Host.hostFromString(s), hostView))
    }
    for (const s of ["example.com:80", "1.2.3.4:443", "[::1]:8080", "[fe80::1%eth0]:1", "example.com", "example.com:", "example.com:080", "example.com:65536",
      "[1.2.3.4]:80", "::1:80", "[::1]", "bücher.de:1", ":80", "[::1]:x", "example.com:0", "example.com:65535", "example.com:-1", "[::]:80", "[2001:db8::1]:443", "127.0.0.1:0"]) {
      add("hostPort/" + s, "hostPort", { s }, res(Host.hostPortFromString(s), (hp) => ({ fmt: Host.formatHostPort(hp), port: hp.port, host: Host.formatHost(hp.host) })))
    }
    const hostsFiles = {
      basic: "127.0.0.1 localhost\n::1 localhost ip6-localhost\n# comment\n10.0.0.1 db.internal db # trailing\n\n10.0.0.2\tcache.internal.\n",
      dupes: "10.0.0.1 a\n10.0.0.1 a A\n10.0.0.2 a\nbad line\n300.0.0.1 x\n10.0.0.3 bad_name ok.name\r\n10.0.0.4 bücher.de",
      empty: "",
      edge: "127.0.0.1   localhost#nospace\n::1\t\tLOCALHOST\r\n2001:0db8:0:0:0:0:0:1  v6.example.com\n10.0.0.1  dup.test\n10.0.0.1  dup.test\n"
    }
    for (const [k, text] of Object.entries(hostsFiles)) {
      const t = Host.parseHostsFile(text)
      add("hostsFile/" + k, "hostsFile", { text }, [...t].map(([n, ips]) => [n, ips.map(NA.formatIp)]))
    }

    // ---- Networks / interfaces ----------------------------------------------------
    const probes = ["10.0.0.0", "10.255.255.255", "11.0.0.0", "192.168.1.77", "0.0.0.0", "255.255.255.255", "::", "::1", "2001:db8::1", "2001:db8:ffff::1", "fe80::1"]
    const netView = (n) => ({
      fmt: IpNetwork.format(n),
      first: NA.formatIp(IpNetwork.firstAddress(n)),
      last: NA.formatIp(IpNetwork.lastAddress(n)),
      count: String(IpNetwork.addressCount(n)),
      prefix: n.prefixLength,
      contains: probes.map((p) => IpNetwork.contains(n, NA.ipFromStringUnsafe(p)))
    })
    const networks = ["10.0.0.0/8", "10.1.2.3/8", "192.168.1.0/24", "192.168.1.77/32", "0.0.0.0/0", "1.2.3.4/33", "1.2.3.4/-1", "1.2.3.4/08", "1.2.3.4", "1.2.3.4/", "/8", "1.2.3.4/8/9",
      "2001:db8::/32", "2001:db8::1/128", "::/0", "fe80::/10", "2001:db8::/129", "fe80::1%eth0/64", "::ffff:0:0/96", "1.2.3.4/ 8", "192.168.1.128/25", "192.168.1.1/31", "192.168.1.1/30", "10.0.0.0/1", "128.0.0.0/1", "192.168.1.0/0", "2001:db8::/64", "2001:db8::/127", "::/1", "8000::/1", "ff00::/8"]
    for (const s of networks) add("network/" + s, "network", { s }, res(IpNetwork.fromString(s), netView))
    const pairs = [["10.0.0.0/8", "10.1.0.0/16"], ["10.1.0.0/16", "10.0.0.0/8"], ["10.0.0.0/8", "11.0.0.0/8"], ["10.0.0.0/8", "10.0.0.0/8"], ["0.0.0.0/0", "1.2.3.0/24"],
      ["2001:db8::/32", "2001:db8:1::/48"], ["10.0.0.0/8", "::/0"], ["192.168.0.0/23", "192.168.1.0/24"], ["10.0.0.0/24", "10.0.1.0/24"], ["2001:db8::/32", "2001:db8::/32"], ["2001:db8::/32", "2001:db9::/32"], ["::/0", "fe80::/10"]]
    for (const [a, b] of pairs) {
      const na = IpNetwork.fromStringUnsafe(a)
      const nb = IpNetwork.fromStringUnsafe(b)
      add("networkPair/" + a + "|" + b, "networkPair", { a, b }, { containsNetwork: IpNetwork.containsNetwork(na, nb), overlaps: IpNetwork.overlaps(na, nb) })
    }
    const ifaceView = (i) => ({ fmt: IpInterface.format(i), address: NA.formatIp(i.address), prefix: i.prefixLength, network: IpNetwork.format(IpNetwork.fromInterface(i)) })
    for (const s of ["192.168.1.77/24", "10.0.0.1", "2001:db8::5/64", "::1", "1.2.3.4/33", "1.2.3.4/", "1.2.3.4/024", "fe80::1/64", "0.0.0.0/0", "255.255.255.255/32", "::/0", "::1/128", "2001:db8::1/129", "fe80::1%eth0/64"]) {
      add("iface/" + s, "iface", { s }, res(IpInterface.fromString(s), ifaceView))
      add("ifaceRequired/" + s, "iface", { s, required: true }, res(IpInterface.fromString(s, { prefix: "required" }), ifaceView))
    }

    // ---- Dns records ---------------------------------------------------------------
    // Field values: addresses as strings, durations as seconds.
    const recordOf = (type, f) => {
      const fields = { ...f }
      if (type === "A") fields.address = NA.ipv4FromString(f.address).success ?? f.address
      if (type === "AAAA") fields.address = NA.ipv6FromString(f.address).success ?? f.address
      if (type === "SOA") for (const k of ["refresh", "retry", "expire", "minimum"]) fields[k] = typeof f[k] === "number" ? Duration.seconds(f[k]) : f[k]
      if (type === "TLSA" && Array.isArray(f.data)) fields.data = new Uint8Array(f.data)
      for (const k of ["target", "exchange", "host", "primary", "replacement"]) {
        if (typeof f[k] === "string" && !(type === "PTR" && k === "host")) {
          const d = Host.domainNameFromString(f[k])
          fields[k] = Result.isSuccess(d) ? d.success : 42
        }
      }
      return Dns.makeRecord(type, fields)
    }
    const records = [
      ["A", { address: "1.2.3.4" }], ["AAAA", { address: "2001:db8::1" }], ["AAAA", { address: "::ffff:1.2.3.4" }],
      ["CNAME", { target: "www.example.com" }], ["CNAME", { target: "Example.COM." }],
      ["MX", { priority: 10, exchange: "mail.example.com" }], ["MX", { priority: 65536, exchange: "mail.example.com" }], ["MX", { priority: -1, exchange: "a.b" }],
      ["TXT", { chunks: ["v=spf1 -all"] }], ["TXT", { chunks: ["a \"quoted\" \\ back", "two"] }], ["TXT", { chunks: ["ü\u0001\u007f"] }], ["TXT", { chunks: [] }], ["TXT", { chunks: [""] }],
      ["SRV", { priority: 0, weight: 5, port: 5060, target: "sip.example.com" }], ["SRV", { priority: 1, weight: 2, port: 70000, target: "x.y" }],
      ["NS", { host: "ns1.example.com" }], ["PTR", { host: "host.example.com" }], ["PTR", { host: "My Printer._ipp._tcp.local" }], ["PTR", { host: "a\\.b\\\\c\\d\"$();@" }], ["PTR", { host: "" }],
      ["SOA", { primary: "ns1.example.com", admin: "hostmaster.example.com", serial: 2024010101, refresh: 7200, retry: 3600, expire: 1209600, minimum: 300 }],
      ["SOA", { primary: "ns1.example.com", admin: "john\\.doe.example.com", serial: 1, refresh: 1, retry: 2, expire: 3, minimum: 4 }],
      ["SOA", { primary: "ns1.example.com", admin: "", serial: 1, refresh: 1, retry: 2, expire: 3, minimum: 4 }],
      ["SOA", { primary: "ns1.example.com", admin: "a.b", serial: 4294967296, refresh: 1, retry: 2, expire: 3, minimum: 4 }],
      ["SOA", { primary: "ns1.example.com", admin: "a.b", serial: 1, refresh: 1.5, retry: 2, expire: 3, minimum: 4 }],
      ["CAA", { critical: false, tag: "issue", value: "letsencrypt.org" }], ["CAA", { critical: true, tag: "iodef", value: "mailto:a@b.c" }], ["CAA", { critical: false, tag: "is-sue", value: "x" }], ["CAA", { critical: false, tag: "", value: "x" }],
      ["NAPTR", { order: 100, preference: 10, flags: "u", service: "E2U+sip", regexp: "!^.*$!sip:info@example.com!", replacement: "." }],
      ["NAPTR", { order: 1, preference: 2, flags: "S", service: "SIP+D2U", regexp: "", replacement: "_sip._udp.example.com" }],
      ["NAPTR", { order: 70000, preference: 2, flags: "S", service: "", regexp: "", replacement: "a.b" }],
      ["TLSA", { certUsage: 3, selector: 1, matchingType: 1, data: [0xde, 0xad, 0xbe, 0xef, 0x01] }], ["TLSA", { certUsage: 256, selector: 1, matchingType: 1, data: [1] }], ["TLSA", { certUsage: 3, selector: 1, matchingType: 1, data: [] }],
      ["MX", { priority: 0, exchange: "mx0.example.com" }],
      ["MX", { priority: 65535, exchange: "mxmax.example.com" }],
      ["SRV", { priority: 0, weight: 0, port: 0, target: "." }],
      ["SRV", { priority: 65535, weight: 65535, port: 65535, target: "svc.example.com" }],
      ["SRV", { priority: -1, weight: 0, port: 80, target: "x.y" }],
      ["SOA", { primary: "ns1.example.com", admin: "a.b", serial: 0, refresh: 0, retry: 0, expire: 0, minimum: 0 }],
      ["SOA", { primary: "ns1.example.com", admin: "a.b", serial: 4294967295, refresh: 60, retry: 60, expire: 60, minimum: 60 }],
      ["CAA", { critical: false, tag: "issuewild", value: "ca.example.org; cansignhttpexchanges=yes" }],
      ["CAA", { critical: true, tag: "contactemail", value: "sec@example.com" }],
      ["NAPTR", { order: 0, preference: 65535, flags: "", service: "", regexp: "", replacement: "." }],
      ["NAPTR", { order: 1, preference: -1, flags: "u", service: "x", regexp: "", replacement: "." }],
      ["TLSA", { certUsage: 0, selector: 0, matchingType: 0, data: [0x00, 0xff] }],
      ["TLSA", { certUsage: 255, selector: 255, matchingType: 255, data: [0xab] }],
      ["TLSA", { certUsage: -1, selector: 0, matchingType: 0, data: [1] }],
      ["TXT", { chunks: ["\u0000\u001f", "line\\n", "café"] }]
    ]
    records.forEach(([type, fields], n) => {
      out.push({ id: "record/" + n + "/" + type, op: "record", in: { type, fields }, out: res(recordOf(type, fields), Dns.formatRecord), tags: [fields.serial > 0xffffffff ? "uint32-serial" : null] })
    })
    add("recordTypes", "recordTypes", null, [...Dns.recordTypes])
    for (const s of ["8.8.8.8", "8.8.8.8:5353", "2001:4860:4860::8888", "[2001:4860:4860::8888]:53", "fe80::1%eth0", "[fe80::1%2]:53", "1.2.3.4:x", "", "dns.google", "::1"]) {
      add("nameServer/" + s, "nameServer", { s }, res(Dns.nameServerFromString(s), NA.formatInet))
    }
    const reasons = ["NotFound", "Timeout", "Temporary", "Refused", "ServerFailure", "BadName", "InvalidResponse", "Unsupported", "Unknown"]
    for (const reason of reasons) {
      for (const [method, recordType] of [["lookup", undefined], ["resolve", "MX"], ["reverse", undefined]]) {
        const e = new Dns.DnsError({ reason, method, hostname: "example.com", recordType })
        add("dnsError/" + reason + "/" + method, "dnsError", { reason, method, hostname: "example.com", recordType: recordType ?? null }, { message: e.message, isTemporary: e.isTemporary, tag: e._tag })
      }
    }

    // ---- static resolver ----------------------------------------------------------
    const zones = {
      basic: {
        hosts: { "Example.com.": ["1.2.3.4", "2001:db8::1", "1.2.3.4"], "other.test": ["10.0.0.1"], "multi.test": ["10.0.0.1"] },
        records: {
          "example.com": [["A", { address: "5.6.7.8" }], ["MX", { priority: 10, exchange: "mail.example.com" }], ["MX", { priority: 10, exchange: "mail.example.com" }], ["TXT", { chunks: ["hello"] }]],
          "4.3.2.1.in-addr.arpa": [["PTR", { host: "ptr.example.com" }], ["PTR", { host: "bad name" }]],
          "8.8.8.8.in-addr.arpa": [["PTR", { host: "bad name" }]]
        }
      },
      badHost: { hosts: { "-bad.com": ["1.2.3.4"] } },
      badIp: { hosts: { "ok.com": ["1.2.3"] } }
    }
    const queries = [
      ["lookup", "example.com"], ["lookup", "EXAMPLE.COM."], ["lookup", "example.com", "IPv4"], ["lookup", "example.com", "IPv6"], ["lookup", "other.test", "IPv6"], ["lookup", "missing.test"], ["lookup", "bad..name"],
      ["resolve", "example.com", "MX"], ["resolve", "example.com", "TXT"], ["resolve", "example.com", "A"], ["resolve", "example.com", "SRV"], ["resolve", "-x.com", "A"],
      ["reverse", "1.2.3.4"], ["reverse", "10.0.0.1"], ["reverse", "8.8.8.8"], ["reverse", "9.9.9.9"], ["reverse", "2001:db8::1"], ["reverse", "nope"]
    ]
    const show = (v) => (typeof v === "string" ? v : Dns.isDnsRecord(v) ? Dns.formatRecord(v) : NA.formatIp(v))
    for (const [name, z] of Object.entries(zones)) {
      const zone = { hosts: z.hosts, records: z.records && Object.fromEntries(Object.entries(z.records).map(([k, rs]) => [k, rs.map(([t, f]) => recordOf(t, f).success)])) }
      const made = Dns.makeStatic(zone)
      if (Result.isFailure(made)) {
        add("static/" + name, "static", { zone: z, queries: [] }, { err: made.failure.message })
        continue
      }
      const dns = made.success
      const results = []
      for (const [m, arg, extra] of queries) {
        const eff = m === "lookup" ? dns.lookup(arg, extra ? { family: extra } : undefined) : m === "resolve" ? dns.resolve(arg, extra) : dns.reverse(arg)
        const exit = await Effect.runPromise(Effect.result(eff))
        results.push(Result.isSuccess(exit) ? { ok: exit.success.map(show) } : { err: exit.failure.message, reason: exit.failure.reason })
      }
      add("static/" + name, "static", { zone: z, queries }, { results })
    }

    // ---- socket error messages ---------------------------------------------------
    const sock = (reason) => new Socket.SocketError({ reason })
    const socketErrors = {
      read: sock(new Socket.SocketReadError({ cause: "boom" })),
      write: sock(new Socket.SocketWriteError({ cause: "boom" })),
      open: sock(new Socket.SocketOpenError({ kind: "Unknown", cause: "boom" })),
      openTimeout: sock(new Socket.SocketOpenError({ kind: "Timeout", cause: "boom" })),
      upgrade: sock(new Socket.SocketUpgradeError({ cause: "boom" })),
      upgradeUnsupported: sock(new Socket.SocketUpgradeError({})),
      close: sock(new Socket.SocketCloseError({ code: 1006 })),
      closeReason: sock(new Socket.SocketCloseError({ code: 4000, closeReason: "bye" }))
    }
    for (const [k, e] of Object.entries(socketErrors)) {
      out.push({ id: "socketError/" + k, op: "socketError", in: { k }, out: { message: e.message, tag: e._tag, reason: e.reason._tag }, tags: [k === "openTimeout" ? "open-kind" : null] })
    }
    const dg = (reason) => new DatagramSocket.DatagramSocketError({ reason })
    const dgErrors = {
      open: dg(new DatagramSocket.DatagramSocketOpenError({ kind: "Unknown", cause: "boom" })),
      read: dg(new DatagramSocket.DatagramSocketReadError({ kind: "Unknown", cause: "boom" })),
      write: dg(new DatagramSocket.DatagramSocketWriteError({ kind: "Unknown", cause: "boom" })),
      closed: dg(new DatagramSocket.DatagramSocketClosedError({})),
      unsupported: dg(new DatagramSocket.DatagramSocketUnsupportedError({ capability: "multicast", runtime: "browser" }))
    }
    // Only the unsupported reason has a message in Effect (the others are the
    // empty Schema.Error default), so the rest compare tags only.
    for (const [k, e] of Object.entries(dgErrors)) {
      add("datagramError/" + k, "datagramError", { k }, k === "unsupported" ? { tag: e._tag, reason: e.reason._tag, message: e.message } : { tag: e._tag, reason: e.reason._tag })
    }
    const srv = {
      open: new SocketServer.SocketServerError({ reason: new SocketServer.SocketServerOpenError({ cause: "boom" }) }),
      unknown: new SocketServer.SocketServerError({ reason: new SocketServer.SocketServerUnknownError({ cause: "boom" }) })
    }
    for (const [k, e] of Object.entries(srv)) add("serverError/" + k, "serverError", { k }, { message: e.message, tag: e._tag, reason: e.reason._tag })
    return out
  }
}