///|
fn build_compressed_dns_response(
  id : UInt16,
  qname : String,
  qtype : Int32,
  ip : @Net.Ipv4Address,
  alias_prefix : String,
) -> Bytes {
  // Hand-crafted RFC 1035 response containing:
  //   Question: <qname> <qtype> (at offset 12), echoing the query as RFC 1035 requires
  //   Answer 1: pointer 0xC0 0x0C -> <qname>, CNAME -> <alias_prefix>.<pointer to qname>
  //   Answer 2: pointer to Answer 1's RDATA -> A <ip>
  let buf : Array[Byte] = []
  fn push_u16(v : Int32) -> Unit {
    buf.push(((v >> 8) & 0xFF).to_byte())
    buf.push((v & 0xFF).to_byte())
  }
  fn push_u32(v : Int32) -> Unit {
    buf.push(((v >> 24) & 0xFF).to_byte())
    buf.push(((v >> 16) & 0xFF).to_byte())
    buf.push(((v >> 8) & 0xFF).to_byte())
    buf.push((v & 0xFF).to_byte())
  }
  fn push_labels(name : String) -> Unit {
    let mut start = 0
    for i = 0; i <= name.length(); i = i + 1 {
      if i == name.length() || name.code_unit_at(i) == 46 {
        let lbl = name[start:i]
        if lbl.length() > 0 {
          buf.push(lbl.length().to_byte())
          for ch in lbl {
            buf.push(ch.to_int().to_byte())
          }
        }
        start = i + 1
      }
    }
  }
  // Header (12 bytes): QR=1, RD=1, RA=1, RCODE=0, QDCOUNT=1, ANCOUNT=2
  push_u16(id.to_int())
  push_u16(0x8180)
  push_u16(1)
  push_u16(2)
  push_u16(0)
  push_u16(0)
  // Question at offset 12: <qname> <qtype> IN
  push_labels(qname)
  buf.push(b'\x00')
  push_u16(qtype)
  push_u16(1) // IN
  // Answer 1: owner = pointer to offset 12 (0xC00C)
  buf.push(b'\xC0')
  buf.push(b'\x0C')
  push_u16(5) // CNAME
  push_u16(1) // IN
  push_u32(120) // TTL
  // RDATA = <alias_prefix> + pointer 0xC0 0x0C
  let rdata_len = 1 + alias_prefix.length() + 2
  push_u16(rdata_len)
  let target_offset = buf.length()
  buf.push(alias_prefix.length().to_byte())
  for ch in alias_prefix {
    buf.push(ch.to_int().to_byte())
  }
  buf.push(b'\xC0')
  buf.push(b'\x0C')
  // Answer 2: owner = pointer to target_offset (chained pointer!), A record
  buf.push((0xC0 | ((target_offset >> 8) & 0x3F)).to_byte())
  buf.push((target_offset & 0xFF).to_byte())
  push_u16(1) // A
  push_u16(1) // IN
  push_u32(120) // TTL
  push_u16(4) // RDLENGTH
  for b in ip.to_bytes() {
    buf.push(b)
  }
  Bytes::from_array(buf[:])
}

///|
async test "Net/live native UDP DNS server end-to-end with DnsResolver::udp" {
  let scope = @Async.AsyncScope::new()
  let udp_srv = expect_ok(
    @Net.DatagramSocket::bind(host="127.0.0.1", port=0, scope~),
  )
  let srv_inet = udp_srv.local_address()
  let ns_addr = @Net.SocketAddress::make("127.0.0.1", srv_inet.port())

  let v4 = @Net.Ipv4Address::parse("198.51.100.42")
  let v6 = @Net.Ipv6Address::parse("2001:db8::42")
  let mx_host = @Net.DomainName::from_string("mail.example.test")
  let srv_host = @Net.DomainName::from_string("sip.example.test")
  let cname_host = @Net.DomainName::from_string("target.example.test")
  let ns_host = @Net.DomainName::from_string("ns1.example.test")
  let soa_admin = @Net.DomainName::from_string("hostmaster.example.test")

  let resolver = @Net.DnsResolver::udp(
    ns_addr,
    timeout=@Concurrent.Duration::seconds(2L),
  )

  @async.with_task_group(tg => {
    let srv_task = tg.spawn(no_wait=true, allow_failure=true, () => {
      while !udp_srv.is_closed() {
        match udp_srv.receive(max_len=4096) {
          Success(pkt) => {
            let req = @Net.DnsMessage::decode(pkt.payload[:]) catch {
              _ => continue
            }
            if req.questions.length() == 0 {
              continue
            }
            let q = req.questions[0]
            if q.name == "compressed.example.test" {
              let qtype = match q.record_type {
                A => 1
                AAAA => 28
                _ => 5
              }
              let raw = build_compressed_dns_response(
                req.id,
                q.name,
                qtype,
                v4,
                "edge",
              )
              ignore(udp_srv.send(raw, pkt.address))
              continue
            }
            let resp : @Net.DnsMessage = match (q.name, q.record_type) {
              ("nxdomain.example.test", _) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 3,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [],
                }
              ("servfail.example.test", _) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 2,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [],
                }
              ("refused.example.test", _) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 5,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [],
                }
              ("formerr.example.test", _) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 1,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [],
                }
              ("app.example.test", A) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 0,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [@Net.DnsRecord::A(v4)],
                }
              ("app.example.test", AAAA) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 0,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [@Net.DnsRecord::AAAA(v6)],
                }
              ("app.example.test", TXT) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 0,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [
                    @Net.DnsRecord::TXT(chunks=[
                      "v=spf1", "include:example.test",
                    ]),
                  ],
                }
              ("app.example.test", MX) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 0,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [@Net.DnsRecord::MX(priority=10, exchange=mx_host)],
                }
              ("_sip._tcp.example.test", SRV) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 0,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [
                    @Net.DnsRecord::SRV(
                      priority=5,
                      weight=20,
                      port=5060,
                      target=srv_host,
                    ),
                  ],
                }
              ("alias.example.test", CNAME) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 0,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [@Net.DnsRecord::CNAME(target=cname_host)],
                }
              ("app.example.test", NS) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 0,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [@Net.DnsRecord::NS(host=ns_host)],
                }
              ("app.example.test", SOA) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 0,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [
                    @Net.DnsRecord::SOA(
                      primary=ns_host,
                      admin=soa_admin.as_string(),
                      serial=2026120101U,
                      refresh=@Concurrent.Duration::seconds(3600L),
                      retry=@Concurrent.Duration::seconds(600L),
                      expire=@Concurrent.Duration::seconds(86400L),
                      minimum=@Concurrent.Duration::seconds(300L),
                    ),
                  ],
                }
              ("42.100.51.198.in-addr.arpa", PTR) =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 0,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [@Net.DnsRecord::PTR(host="app.example.test")],
                }
              _ =>
                {
                  id: req.id,
                  is_response: true,
                  rcode: 3,
                  recursion_desired: true,
                  recursion_available: true,
                  questions: [q],
                  answers: [],
                }
            }
            let bytes = resp.encode_response() catch { _ => continue }
            ignore(udp_srv.send(bytes, pkt.address))
          }
          _ => break
        }
      }
    })

    // A, AAAA, dual-stack lookup, TXT, MX, SRV, CNAME, NS, SOA, PTR
    assert_eq(expect_ok(resolver.resolve_a("app.example.test")), [v4])
    assert_eq(expect_ok(resolver.resolve_aaaa("app.example.test")), [v6])
    let both = expect_ok(resolver.lookup("app.example.test"))
    assert_eq(both, [@Net.IpAddress::V4(v4), @Net.IpAddress::V6(v6)])

    let txts = expect_ok(resolver.resolve("app.example.test", TXT))
    assert_eq(txts, [
      @Net.DnsRecord::TXT(chunks=["v=spf1", "include:example.test"]),
    ])

    let mxs = expect_ok(resolver.resolve("app.example.test", MX))
    assert_eq(mxs, [@Net.DnsRecord::MX(priority=10, exchange=mx_host)])

    let srvs = expect_ok(resolver.resolve("_sip._tcp.example.test", SRV))
    assert_eq(srvs, [
      @Net.DnsRecord::SRV(priority=5, weight=20, port=5060, target=srv_host),
    ])

    let cnames = expect_ok(resolver.resolve("alias.example.test", CNAME))
    assert_eq(cnames, [@Net.DnsRecord::CNAME(target=cname_host)])

    let nss = expect_ok(resolver.resolve("app.example.test", NS))
    assert_eq(nss, [@Net.DnsRecord::NS(host=ns_host)])

    let soas = expect_ok(resolver.resolve("app.example.test", SOA))
    assert_eq(soas.length(), 1)

    let rev = expect_ok(resolver.reverse(@Net.IpAddress::V4(v4)))
    assert_eq(rev, [@Net.DomainName::from_string("app.example.test")])

    // Compressed-pointer packet (chained pointers in both owner and CNAME RDATA)
    let comp_cname = expect_ok(
      resolver.resolve("compressed.example.test", CNAME),
    )
    assert_eq(comp_cname, [
      @Net.DnsRecord::CNAME(
        target=@Net.DomainName::from_string("edge.compressed.example.test"),
      ),
    ])
    let comp_a = expect_ok(resolver.resolve_a("compressed.example.test"))
    assert_eq(comp_a, [v4])

    // Error RCODE mappings
    assert_true(
      resolver.resolve("nxdomain.example.test", A)
      is Failure(DnsError(reason=NotFound, ..)),
    )
    assert_true(
      resolver.resolve("servfail.example.test", A)
      is Failure(DnsError(reason=ServerFailure, ..)),
    )
    assert_true(
      resolver.resolve("refused.example.test", A)
      is Failure(DnsError(reason=Refused, ..)),
    )
    assert_true(
      resolver.resolve("formerr.example.test", A)
      is Failure(DnsError(reason=FormatError, ..)),
    )

    srv_task.cancel()
    udp_srv.close()
  })

  // Timeout against a silent UDP socket that never replies
  let silent = expect_ok(
    @Net.DatagramSocket::bind(host="127.0.0.1", port=0, scope~),
  )
  let fast_resolver = @Net.DnsResolver::udp(
    @Net.SocketAddress::make("127.0.0.1", silent.local_address().port()),
    timeout=@Concurrent.Duration::millis(80L),
  )
  let timed_out = fast_resolver.resolve("timeout.example.test", A)
  assert_true(timed_out is Failure(DnsError(reason=Timeout, ..)))

  let _ = scope.close_sequential(Succeeded, 5000)
}

///|
async fn read_exact_bytes(
  sock : @Net.Socket,
  n : Int32,
) -> @Concurrent.Outcome[Bytes?, @Net.SocketError] noraise {
  let acc : Array[Byte] = Array(capacity=n)
  while acc.length() < n {
    match sock.read() {
      Success(Some(chunk)) =>
        for b in chunk {
          acc.push(b)
        }
      Success(None) =>
        if acc.length() == 0 {
          return Success(None)
        } else {
          return Failure(
            ReadError("unexpected EOF after \{acc.length()}/\{n} bytes"),
          )
        }
      Failure(e) => return Failure(e)
      FailureWithCleanup(e, c) => return FailureWithCleanup(e, c)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      Defect(d) => return Defect(d)
    }
  }
  Success(Some(Bytes::from_array(acc[:])))
}

///|
fn encode_u32_be(n : Int32) -> Bytes {
  Bytes::from_array([
    ((n >> 24) & 0xFF).to_byte(),
    ((n >> 16) & 0xFF).to_byte(),
    ((n >> 8) & 0xFF).to_byte(),
    (n & 0xFF).to_byte(),
  ])
}

///|
fn decode_u32_be(b : Bytes) -> Int32 {
  ((b[0].to_int() & 0xFF) << 24) |
  ((b[1].to_int() & 0xFF) << 16) |
  ((b[2].to_int() & 0xFF) << 8) |
  (b[3].to_int() & 0xFF)
}

///|
async test "Net/live stress: 32 concurrent TCP clients x 64 KiB with max_connections=8" {
  let payload_size = 65536
  let client_count = 32
  let chunk_size = 4096

  // Framed echo handler: reads 4-byte length + exact payload, echoes them back
  let handler : async (@Net.Socket, @Async.AsyncScope) -> Unit = async fn(
    sock,
    _conn_scope,
  ) {
    // Accumulate incoming stream bytes and echo exact 4 + length frame back
    let acc : Array[Byte] = Array(capacity=payload_size + 4)
    let mut expected_total = -1
    while true {
      match sock.read() {
        Success(Some(chunk)) => {
          for b in chunk {
            acc.push(b)
          }
          if expected_total < 0 && acc.length() >= 4 {
            let hdr = Bytes::from_array([acc[0], acc[1], acc[2], acc[3]])
            expected_total = 4 + decode_u32_be(hdr)
          }
          if expected_total > 0 && acc.length() >= expected_total {
            let all = Bytes::from_array(acc[:])
            let mut off = 0
            while off < expected_total {
              let end = if off + chunk_size < expected_total {
                off + chunk_size
              } else {
                expected_total
              }
              let slice = all[off:end].to_owned()
              match sock.write(slice) {
                Success(_) => ()
                _ => return
              }
              off = end
            }
            return
          }
        }
        _ => return
      }
    }
  }

  let total_verified : Ref[Int64] = { val: 0L, }

  let outcome = @Net.SocketServer::with_listen(handler, max_connections=8, async fn(
    addr,
  ) {
    let ids : Array[Int32] = Array::makei(client_count, i => i)
    let res = @Async.for_each_concurrent(ids[:], async fn(cid, _idx) {
      let out = @Net.Socket::with_connect(addr.host, addr.port, async fn(
        client,
      ) {
        let seed = (cid * 31 + 7) & 0xFF
        let expected = Bytes::makei(payload_size, i => {
          ((seed + i * 17) & 0xFF).to_byte()
        })
        // Send 4-byte length header
        match client.write(encode_u32_be(payload_size)) {
          Success(_) => ()
          Failure(e) => return Failure(e)
          other => return other
        }
        // Stream 64 KiB in 4 KiB chunks
        let mut off = 0
        while off < payload_size {
          let end = off + chunk_size
          match client.write(expected[off:end].to_owned()) {
            Success(_) => ()
            Failure(e) => return Failure(e)
            other => return other
          }
          off = end
        }
        // Read back 4 + 65536 bytes
        match read_exact_bytes(client, 4 + payload_size) {
          Success(Some(echoed)) => {
            if echoed.length() != 4 + payload_size {
              return Failure(
                ReadError("client \{cid} length mismatch: \{echoed.length()}"),
              )
            }
            let echoed_len = decode_u32_be(echoed[0:4].to_owned())
            if echoed_len != payload_size {
              return Failure(
                ReadError("client \{cid} header mismatch: \{echoed_len}"),
              )
            }
            for i = 0; i < payload_size; i = i + 1 {
              if echoed[4 + i] != expected[i] {
                return Failure(ReadError("client \{cid} byte mismatch at \{i}"))
              }
            }
            total_verified.val = total_verified.val + payload_size.to_int64()
            Success(())
          }
          Success(None) => Failure(ReadError("client \{cid} unexpected EOF"))
          Failure(e) => Failure(e)
          FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
          Interrupted(r) => Interrupted(r)
          InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
          Defect(d) => Defect(d)
        }
      })
      match out {
        Success(_) => Success(())
        Failure(e) =>
          Failure(@Net.SocketServerError::ServerUnknownError(e.message()))
        FailureWithCleanup(e, c) =>
          FailureWithCleanup(
            @Net.SocketServerError::ServerUnknownError(e.message()),
            c,
          )
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
        Defect(d) => Defect(d)
      }
    })
    match res {
      Success(_) => Success(())
      Failure(e) => Failure(e)
      FailureWithCleanup(e, c) => FailureWithCleanup(e, c)
      Interrupted(r) => Interrupted(r)
      InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
      Defect(d) => Defect(d)
    }
  })

  assert_true(outcome is Success(_))
  assert_eq(total_verified.val, (client_count * payload_size).to_int64())
}

///|
async test "Net/live fault injection: abrupt disconnect, cancellation, closed port, & plain-TCP TLS failure" {
  // 1. Abrupt client disconnect mid-stream does not crash server; subsequent client succeeds
  let abrupt_eofs : Ref[Int32] = { val: 0, }
  let handler : async (@Net.Socket, @Async.AsyncScope) -> Unit = async fn(
    sock,
    _scope,
  ) {
    match read_exact_bytes(sock, 4096) {
      Success(Some(data)) => ignore(sock.write(data[0:16].to_owned()))
      _ => abrupt_eofs.val = abrupt_eofs.val + 1
    }
  }
  let fault_res = @Net.SocketServer::with_listen(handler, async fn(addr) {
    // Abruptly disconnect after sending only 64 of 4096 promised bytes
    let c1 = expect_ok(@Net.Socket::connect(addr.host, addr.port))
    let _ = expect_ok(c1.write(Bytes::make(64, b'\xAA')))
    c1.close()
    // wait (bounded) until the server observed the abrupt EOF; under load the
    // handler may run well after 25 ms, and closing the server cancels it
    for _ in 0..<1000 {
      if abrupt_eofs.val >= 1 {
        break
      }
      let _ = @Async.sleep(@Concurrent.Duration::millis(10L))
    }

    // Healthy client after abrupt disconnect still succeeds
    let c2_res = @Net.Socket::with_connect(addr.host, addr.port, async fn(c2) {
      let _ = expect_ok(c2.write(Bytes::make(4096, b'\x55')))
      read_exact_bytes(c2, 16)
    })
    assert_eq(expect_ok(c2_res), Some(Bytes::make(16, b'\x55')))
    Success(())
  })
  assert_true(fault_res is Success(_))
  assert_true(abrupt_eofs.val >= 1)

  // 2. Connect to closed port -> Failure(OpenError(_))
  // under parallel load another process can grab a just-released ephemeral
  // port, so try a few fresh ones
  let mut dead_addr = None
  for _ in 0..<5 {
    let tmp_srv = expect_ok(@Net.SocketServer::listen(host="127.0.0.1", port=0))
    let addr = tmp_srv.address()
    tmp_srv.close()
    match @Net.Socket::connect(addr.host, addr.port) {
      Failure(OpenError(_)) => {
        dead_addr = Some(addr)
        break
      }
      Success(sock) => sock.close()
      _ => ()
    }
  }
  guard dead_addr is Some(dead_addr) else { fail("no refused port found") }
  let closed_tls = @Net.Socket::with_connect_tls(
    dead_addr.host,
    dead_addr.port,
    _sock => Success(()),
    trust=NoVerification,
  )
  assert_true(closed_tls is Failure(OpenError(_)))

  // 3. Socket::connect_tls against a plain non-TLS local TCP listener -> clean SocketError (no hang/crash)
  let plain_handler : async (@Net.Socket, @Async.AsyncScope) -> Unit = async fn(
    sock,
    _scope,
  ) {
    ignore(sock.write_string("HTTP/1.1 400 Bad Request\r\n\r\n"))
    sock.close()
  }
  let tls_fault_res = @Net.SocketServer::with_listen(plain_handler, async fn(
    addr,
  ) {
    let tls_out = @Net.Socket::connect_tls(
      addr.host,
      addr.port,
      server_name="localhost",
      trust=NoVerification,
    )
    assert_true(
      tls_out is Failure(UpgradeError(_)) || tls_out is Failure(OpenError(_)),
    )
    Success(())
  })
  assert_true(tls_fault_res is Success(_))

  // 4. Server handler cancellation while client is connected runs connection finalizers cleanly
  let cancel_fin : Ref[Int32] = { val: 0, }
  let cancel_srv = expect_ok(
    @Net.SocketServer::listen(host="127.0.0.1", port=0),
  )
  let cancel_addr = cancel_srv.address()
  let srv_scope = @Async.AsyncScope::new()
  @async.with_task_group(tg => {
    let srv_task = tg.spawn(no_wait=true, allow_failure=true, () => {
      ignore(
        cancel_srv.run(
          async fn(sock, conn_scope) {
            let _ = conn_scope.add_finalizer("cancelled-conn", _status => {
              cancel_fin.val = cancel_fin.val + 1
              Ok(())
            })
            // Block reading until cancelled
            ignore(sock.read())
          },
          srv_scope,
        ),
      )
    })
    let cli = expect_ok(
      @Net.Socket::connect(cancel_addr.host, cancel_addr.port),
    )
    let _ = @Async.sleep(@Concurrent.Duration::millis(25L))
    srv_task.cancel()
    let _ = srv_scope.close_sequential(Succeeded, 5000)
    cli.close()
  })
  assert_true(cancel_fin.val >= 1)
}

///|
async test "Net/live native WebSocketConn::with_connect RFC 6455 echo and upgrade error" {
  // 1. Real RFC 6455 localhost WebSocket handshake, Text, Binary, Ping, and clean close
  @async.with_task_group(tg => {
    let http_srv = @http.Server::Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_srv.local_addr().port.to_int()
    let seen_header : Ref[String?] = { val: None, }
    tg.spawn_bg(() => {
      defer http_srv.close()
      let conn = http_srv.accept()
      defer conn.close()
      let req = conn.read_request()
      seen_header.val = req.headers.get(@http.CaseInsensitiveString("X-Wave"))
      let ws = @websocket.from_http_server(req, conn)
      defer ws.close()
      // Echo 2 frames then close cleanly
      for _i = 0; _i < 2; _i = _i + 1 {
        let msg = ws.recv()
        match msg.kind {
          Text => ws.send_text(msg.text.read_all())
          Binary => ws.send_binary(msg.read_all())
        }
      }
      ws.send_close()
    })

    let ws_out = @Net.WebSocketConn::with_connect(
      "ws://127.0.0.1:\{port}",
      headers=[("X-Wave", "6")],
      async fn(ws) {
        let ping_ok : Ref[Bool] = { val: false, }
        @async.with_task_group(client_tg => {
          let sender_task = client_tg.spawn(() => {
            ping_ok.val = ws.ping(payload=b"hb"[:]) is Success(_)
            let _ = expect_ok(ws.send_text("hello-live-ws"[:]))
            let _ = expect_ok(ws.send_bytes(b"\x01\x02\xFE\xFF"[:]))
          })
          assert_eq(
            expect_ok(ws.recv()),
            Some(@Net.WebSocketMessage::Text("hello-live-ws")),
          )
          assert_eq(
            expect_ok(ws.recv()),
            Some(@Net.WebSocketMessage::Binary(b"\x01\x02\xFE\xFF")),
          )
          assert_eq(expect_ok(ws.recv()), None)
          sender_task.wait()
        })
        assert_true(ping_ok.val)
        Success(())
      },
    )
    assert_true(ws_out is Success(_))
    assert_eq(seen_header.val, Some("6"))
  })

  // 2. WebSocketConn::connect to a plain non-WS TCP server returns clean Failure
  let plain_res = @Net.SocketServer::with_listen(
    async fn(sock, _scope) {
      ignore(
        sock.write_string("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n"),
      )
      sock.close()
    },
    async fn(addr) {
      let ws_err = @Net.WebSocketConn::connect("ws://\{addr.host}:\{addr.port}")
      assert_true(ws_err is Failure(_))
      Success(())
    },
  )
  assert_true(plain_res is Success(_))
}
