///|
/// One frame read raw off the server side of a WebSocket connection.
priv struct DeepFrame {
  fin : Bool
  opcode : Int32
  masked : Bool
  payload : Bytes
}

///|
/// Read one client frame from the raw HTTP connection and unmask it.
async fn deep_read_frame(conn : @http.ServerConnection) -> DeepFrame {
  let hdr = conn.read_exactly(2)
  let b0 = hdr[0].to_int()
  let b1 = hdr[1].to_int()
  let mut len = b1 & 0x7F
  if len == 126 {
    let ext = conn.read_exactly(2)
    len = (ext[0].to_int() << 8) | ext[1].to_int()
  } else if len == 127 {
    let ext = conn.read_exactly(8)
    len = (ext[4].to_int() << 24) |
      (ext[5].to_int() << 16) |
      (ext[6].to_int() << 8) |
      ext[7].to_int()
  }
  let masked = (b1 & 0x80) != 0
  let key = if masked { conn.read_exactly(4) } else { b"\x00\x00\x00\x00" }
  let raw = if len == 0 { b"" } else { conn.read_exactly(len) }
  {
    fin: (b0 & 0x80) != 0,
    opcode: b0 & 0x0F,
    masked,
    payload: Bytes::makei(len, i => {
      (raw[i].to_int() ^ key[i % 4].to_int()).to_byte()
    }),
  }
}

///|
/// Encode an unmasked server frame with first header byte `b0`.
fn deep_frame(b0 : Int32, payload : Bytes) -> Bytes {
  let out : Array[Byte] = [b0.to_byte()]
  let n = payload.length()
  if n < 126 {
    out.push(n.to_byte())
  } else {
    out.push(b'\x7E')
    out.push(((n >> 8) & 0xFF).to_byte())
    out.push((n & 0xFF).to_byte())
  }
  for b in payload {
    out.push(b)
  }
  Bytes::from_array(out[:])
}

///|
fn deep_close_payload(code : Int32, reason : String) -> Bytes {
  let out : Array[Byte] = [
    ((code >> 8) & 0xFF).to_byte(),
    (code & 0xFF).to_byte(),
  ]
  for b in @utf8.encode(reason[:]) {
    out.push(b)
  }
  Bytes::from_array(out[:])
}

///|
fn deep_close_code(frame : DeepFrame) -> Int32 {
  if frame.payload.length() < 2 {
    -1
  } else {
    (frame.payload[0].to_int() << 8) | frame.payload[1].to_int()
  }
}

///|
/// Run `server_side` against one upgraded raw connection and `client_side` against
/// its `ws://` URL, bounded by a generous timeout so a regression cannot hang.
async fn deep_with_raw_ws_server(
  server_side : async (@http.ServerConnection) -> Unit,
  client_side : async (String) -> Unit,
) -> Unit {
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
      let port = server.local_addr().port
      tg.spawn_bg(() => {
        defer server.close()
        let conn = server.accept()
        defer conn.close()
        let request = conn.read_request()
        // The upgraded connection is in passthrough mode: frames are crafted and
        // parsed by hand on `conn` so the client's exact wire behaviour is checked.
        let _ws = @websocket.from_http_server(request, conn)
        server_side(conn)
      })
      client_side("ws://127.0.0.1:\{port}/")
    })
  })
}

///|
async test "Net/deep live WebSocket: fragmented text with an interleaved ping gets a masked pong" {
  deep_with_raw_ws_server(
    conn => {
      conn.write(deep_frame(0x01, b"Hel"))
      conn.write(deep_frame(0x89, b"pp"))
      conn.write(deep_frame(0x80, b"lo"))
      let pong = deep_read_frame(conn)
      assert_eq(pong.opcode, 0xA)
      assert_true(pong.fin)
      assert_true(pong.masked)
      assert_eq(pong.payload, b"pp")
      let reply = deep_read_frame(conn)
      assert_eq(reply.opcode, 0x1)
      assert_true(reply.masked)
      assert_eq(reply.payload, b"ok")
    },
    url => {
      let conn = deep_ok(@Net.WebSocketConn::connect(url))
      defer conn.close()
      assert_eq(deep_ok(conn.recv()), Some(Text("Hello")))
      deep_ok(conn.send_text("ok"))
      // wait for the server to finish before closing
      ignore(conn.recv())
    },
  )
}

///|
async test "Net/deep live WebSocket: invalid UTF-8 text fails recv and sends Close 1007" {
  deep_with_raw_ws_server(
    conn => {
      conn.write(deep_frame(0x81, b"\xC3\x28"))
      let close = deep_read_frame(conn)
      assert_eq(close.opcode, 0x8)
      assert_true(close.masked)
      assert_eq(deep_close_code(close), 1007)
    },
    url => {
      let conn = deep_ok(@Net.WebSocketConn::connect(url))
      defer conn.close()
      assert_true(conn.recv() is Failure(_))
      assert_true(conn.is_closed())
      assert_true(conn.send_text("x") is Failure(WriteError(_)))
    },
  )
}

///|
async test "Net/deep live WebSocket: peer close codes map to None or CloseError" {
  deep_with_raw_ws_server(
    conn => {
      conn.write(deep_frame(0x82, b"\x01\x02"))
      conn.write(deep_frame(0x88, deep_close_payload(4001, "bye")))
      // the client echoes the close frame (RFC 6455 5.5.1)
      let echo = deep_read_frame(conn)
      assert_eq(echo.opcode, 0x8)
      assert_eq(deep_close_code(echo), 4001)
    },
    url => {
      let conn = deep_ok(@Net.WebSocketConn::connect(url))
      defer conn.close()
      assert_eq(deep_ok(conn.recv()), Some(Binary(b"\x01\x02")))
      assert_true(conn.recv() is Failure(CloseError(code=4001, reason="bye")))
      assert_true(conn.is_closed())
      assert_eq(deep_ok(conn.recv()), None)
    },
  )
  deep_with_raw_ws_server(
    conn => {
      conn.write(deep_frame(0x88, deep_close_payload(1000, "")))
      let echo = deep_read_frame(conn)
      assert_eq(echo.opcode, 0x8)
      assert_eq(deep_close_code(echo), 1000)
    },
    url => {
      let conn = deep_ok(@Net.WebSocketConn::connect(url))
      defer conn.close()
      assert_eq(deep_ok(conn.recv()), None)
    },
  )
}

///|
async test "Net/deep live WebSocket: unknown opcode fails recv" {
  deep_with_raw_ws_server(
    conn => {
      conn.write(deep_frame(0x83, b"zz"))
      // a protocol error closes with 1002; tolerate the peer dropping the TCP
      // connection right after
      let close = deep_read_frame(conn)
      assert_eq(close.opcode, 0x8)
      assert_eq(deep_close_code(close), 1002)
    },
    url => {
      let conn = deep_ok(@Net.WebSocketConn::connect(url))
      defer conn.close()
      assert_true(conn.recv() is Failure(_))
      assert_true(conn.is_closed())
    },
  )
}

///|
async test "Net/deep live WebSocket: max_message_size admits the limit and closes with 1009 past it" {
  deep_with_raw_ws_server(
    conn => {
      conn.write(deep_frame(0x82, b"12345678"))
      // a fragmented message whose total exceeds the limit
      conn.write(deep_frame(0x02, b"12345"))
      conn.write(deep_frame(0x80, b"6789"))
      let close = deep_read_frame(conn)
      assert_eq(close.opcode, 0x8)
      assert_true(close.masked)
      assert_eq(deep_close_code(close), 1009)
    },
    url => {
      let conn = deep_ok(
        @Net.WebSocketConn::connect(
          url,
          options=@Net.WebSocketOptions::new(max_message_size=Some(8)),
        ),
      )
      defer conn.close()
      assert_eq(deep_ok(conn.recv()), Some(Binary(b"12345678")))
      assert_true(conn.recv() is Failure(CloseError(code=1009, ..)))
      assert_true(conn.is_closed())
    },
  )
  // text messages within the limit are decoded after reassembly
  deep_with_raw_ws_server(
    conn => {
      let text = @utf8.encode("héllo wörld")
      conn.write(deep_frame(0x01, text[0:2].to_owned()))
      conn.write(deep_frame(0x80, text[2:].to_owned()))
      let reply = deep_read_frame(conn)
      assert_eq(reply.payload, b"done")
    },
    url => {
      let conn = deep_ok(
        @Net.WebSocketConn::connect(
          url,
          options=@Net.WebSocketOptions::new(max_message_size=Some(64)),
        ),
      )
      defer conn.close()
      assert_eq(deep_ok(conn.recv()), Some(Text("héllo wörld")))
      deep_ok(conn.send_text("done"))
      ignore(conn.recv())
    },
  )
}

///|
async test "Net/deep live WebSocket: send_close and with_connect send a masked Close frame" {
  deep_with_raw_ws_server(
    conn => {
      let close = deep_read_frame(conn)
      assert_eq(close.opcode, 0x8)
      assert_true(close.masked)
      assert_eq(close.payload, deep_close_payload(4000, "done"))
    },
    url => {
      let conn = deep_ok(@Net.WebSocketConn::connect(url))
      defer conn.close()
      assert_true(conn.send_close(code=1005) is Failure(WriteError(_)))
      deep_ok(conn.send_close(code=4000, reason="done"))
      assert_true(conn.is_closed())
      assert_true(conn.send_text("late") is Failure(WriteError(_)))
    },
  )
  deep_with_raw_ws_server(
    conn => {
      let msg = deep_read_frame(conn)
      assert_eq(msg.payload, b"hi")
      let close = deep_read_frame(conn)
      assert_eq(close.opcode, 0x8)
      assert_eq(deep_close_code(close), 1000)
    },
    url => {
      let out = @Net.WebSocketConn::with_connect(url, conn => {
        conn.send_text("hi")
      })
      assert_true(out is Success(_))
    },
  )
}

///|
async test "Net/deep live WebSocket: ping resolves on pong and fails when the peer closes first" {
  // happy path: pong delivered while a concurrent recv is running
  deep_with_raw_ws_server(
    conn => {
      let ping = deep_read_frame(conn)
      assert_eq(ping.opcode, 0x9)
      assert_true(ping.masked)
      assert_eq(ping.payload, b"hi")
      conn.write(deep_frame(0x8A, b"hi"))
      conn.write(deep_frame(0x81, b"after"))
    },
    url => {
      let conn = deep_ok(@Net.WebSocketConn::connect(url))
      defer conn.close()
      @async.with_task_group(tg => {
        let received = tg.spawn(() => deep_ok(conn.recv()))
        assert_true(conn.ping(payload=b"hi"[:]) is Success(_))
        assert_eq(received.wait(), Some(Text("after")))
      })
      assert_true(conn.ping(payload=Bytes::make(126, b'x')[:]) is Failure(_))
    },
  )
  // the peer drops the connection instead of answering: ping must not hang
  deep_with_raw_ws_server(
    conn => {
      let ping = deep_read_frame(conn)
      assert_eq(ping.opcode, 0x9)
    },
    url => {
      let conn = deep_ok(@Net.WebSocketConn::connect(url))
      defer conn.close()
      @async.with_task_group(tg => {
        tg.spawn_bg(() => ignore(conn.recv()))
        assert_true(conn.ping(payload=b"never"[:]) is Failure(_))
      })
      assert_true(conn.is_closed())
    },
  )
  // a local close wakes a pending ping as well
  let first_ping_seen : Ref[Bool] = { val: false, }
  deep_with_raw_ws_server(
    conn => {
      ignore(deep_read_frame(conn))
      first_ping_seen.val = true
      ignore(conn.read())
    },
    url => {
      let conn = deep_ok(@Net.WebSocketConn::connect(url))
      defer conn.close()
      @async.with_task_group(tg => {
        let pinged = tg.spawn(() => conn.ping(payload=b"p1"[:]))
        // the server has read the first ping, so it is waiting for its pong
        net_wait_until("first ping on the wire", () => first_ping_seen.val)
        // a duplicate payload is rejected instead of crashing the process
        assert_true(conn.ping(payload=b"p1"[:]) is Failure(_))
        conn.close()
        assert_true(pinged.wait() is Failure(_))
      })
    },
  )
}

///|
async test "Net/deep live WebSocket: concurrent large sends from two tasks arrive intact" {
  let size = 20000
  deep_with_raw_ws_server(
    conn => {
      let messages : Array[Array[Byte]] = []
      let mut current : Array[Byte] = []
      while messages.length() < 2 {
        let f = deep_read_frame(conn)
        assert_true(f.masked)
        assert_true(f.opcode == 0x2 || f.opcode == 0x0)
        // a new message only starts after the previous one finished
        assert_eq(f.opcode == 0x2, current.is_empty())
        for b in f.payload {
          current.push(b)
        }
        if f.fin {
          messages.push(current)
          current = []
        }
      }
      let firsts = messages.map(m => m[0])
      firsts.sort()
      assert_eq(firsts, [b'a', b'b'])
      for m in messages {
        assert_eq(m.length(), size)
        assert_true(m.iter().all(b => b == m[0]))
      }
      conn.write(deep_frame(0x81, b"ack"))
    },
    url => {
      let conn = deep_ok(@Net.WebSocketConn::connect(url))
      defer conn.close()
      @async.with_task_group(tg => {
        tg.spawn_bg(() => deep_ok(conn.send_bytes(Bytes::make(size, b'a')[:])))
        tg.spawn_bg(() => deep_ok(conn.send_bytes(Bytes::make(size, b'b')[:])))
      })
      assert_eq(deep_ok(conn.recv()), Some(Text("ack")))
    },
  )
}

///|
async test "Net/deep live open timeouts and refused connections map to OpenError" {
  // a closed port fails fast; under parallel load another process can grab a
  // just-released ephemeral port, so try a few fresh ones
  let mut closed_port = 0
  let mut refused = false
  for _ in 0..<5 {
    let probe = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    closed_port = probe.local_addr().port.to_int()
    probe.close()
    match @Net.Socket::connect("127.0.0.1", closed_port) {
      Failure(OpenError(_)) => {
        refused = true
        break
      }
      Success(sock) => sock.close()
      _ => ()
    }
  }
  assert_true(refused)
  assert_true(
    @Net.WebSocketConn::connect("ws://127.0.0.1:\{closed_port}/") is Failure(_),
  )
  // a server that accepts but never answers the upgrade hits the open timeout
  @async.with_timeout(20000, () => {
    let silent = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    defer silent.close()
    let port = silent.local_addr().port
    let held : Ref[@http.ServerConnection?] = { val: None, }
    @async.with_task_group(tg => {
      tg.spawn_bg(no_wait=true, () => {
        let c = silent.accept()
        held.val = Some(c)
      })
      let out = @Net.WebSocketConn::connect(
        "ws://127.0.0.1:\{port}/",
        timeout=@Concurrent.Duration::millis(300L),
      )
      assert_true(out is Failure(OpenError(_)))
    })
    if held.val is Some(c) {
      c.close()
    }
  })
  // a timeout that is long enough does not get in the way
  let ok = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  defer ok.close()
  let sock = deep_ok(
    @Net.Socket::connect(
      "127.0.0.1",
      ok.local_addr().port.to_int(),
      timeout=@Concurrent.Duration::seconds(10L),
    ),
  )
  sock.close()
}

///|
fn deep_dns_answer(
  query : @Net.DnsMessage,
  answers : Array[@Net.DnsRecord],
) -> Bytes raise {
  let resp : @Net.DnsMessage = {
    id: query.id,
    is_response: true,
    rcode: 0,
    recursion_desired: true,
    recursion_available: true,
    questions: query.questions,
    answers,
  }
  resp.encode_response()
}

///|
async test "Net/deep live DNS UDP: stray, garbage, wrong-id, and foreign datagrams are ignored" {
  let srv = deep_ok(@Net.DatagramSocket::bind(host="127.0.0.1", port=0))
  defer srv.close()
  let intruder = deep_ok(@Net.DatagramSocket::bind(host="127.0.0.1", port=0))
  defer intruder.close()
  let resolver = @Net.DnsResolver::udp(
    @Net.SocketAddress::make("127.0.0.1", srv.local_address().port()),
    timeout=@Concurrent.Duration::seconds(10L),
  )
  let real = @Net.Ipv4Address::parse("192.0.2.10")
  let fake = @Net.Ipv4Address::parse("203.0.113.66")
  @async.with_task_group(tg => {
    tg.spawn_bg(no_wait=true, () => {
      let pkt = deep_ok(srv.receive(max_len=4096))
      let query = @Net.DnsMessage::decode(pkt.payload[:]) catch {
        _ => fail("bad query")
      }
      let client = pkt.address
      // 1. garbage shorter than a header, and a non-response with the right id
      deep_ok(srv.send(b"\xFF\x00garbage", client))
      deep_ok(
        srv.send(
          @Net.DnsMessage::encode_query(query.id, "app.example.test", A),
          client,
        ),
      )
      // 2. a response with the wrong id
      let wrong_id : @Net.DnsMessage = {
        ..@Net.DnsMessage::decode(deep_dns_answer(query, [A(fake)])[:]),
        id: query.id ^ 0x5A5A,
      }
      deep_ok(srv.send(wrong_id.encode_response(), client))
      // 3. a response for a different question
      let other_q : @Net.DnsMessage = {
        id: query.id,
        is_response: true,
        rcode: 0,
        recursion_desired: true,
        recursion_available: true,
        questions: [{ name: "evil.example.test", record_type: A, }],
        answers: [A(fake)],
      }
      deep_ok(srv.send(other_q.encode_response(), client))
      // 4. a well-formed answer with the right id from a foreign address
      deep_ok(intruder.send(deep_dns_answer(query, [A(fake)]), client))
      // 5. finally the genuine answer
      deep_ok(srv.send(deep_dns_answer(query, [A(real)]), client))
    })
    @async.with_timeout(20000, () => {
      // before the fix the first garbage datagram failed the lookup and the
      // foreign answer was accepted
      assert_eq(deep_ok(resolver.resolve_a("app.example.test")), [real])
    })
  })
}

///|
async test "Net/deep live DNS UDP: a truncated (TC=1) answer is retried over TCP" {
  @async.with_timeout(20000, () => {
    // UDP and TCP listeners must share a port number: take a free UDP port and
    // claim the same TCP port, retrying if another process races for it.
    let mut pair : (@socket.TcpServer, @Net.DatagramSocket)? = None
    for attempt = 0; attempt < 20 && pair is None; attempt = attempt + 1 {
      let udp = deep_ok(@Net.DatagramSocket::bind(host="127.0.0.1", port=0))
      let udp_port = udp.local_address().port()
      let tcp = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:\{udp_port}")) catch {
        _ => {
          udp.close()
          continue
        }
      }
      pair = Some((tcp, udp))
    }
    guard pair is Some((tcp, udp)) else { fail("could not bind UDP+TCP pair") }
    defer tcp.close()
    defer udp.close()
    let port = udp.local_address().port()
    let answer = @Net.Ipv4Address::parse("192.0.2.77")
    let resolver = @Net.DnsResolver::udp(
      @Net.SocketAddress::make("127.0.0.1", port),
      timeout=@Concurrent.Duration::seconds(10L),
    )
    @async.with_task_group(tg => {
      tg.spawn_bg(no_wait=true, () => {
        let pkt = deep_ok(udp.receive(max_len=4096))
        let query = @Net.DnsMessage::decode(pkt.payload[:]) catch {
          _ => fail("bad query")
        }
        let partial = deep_dns_answer(query, [])
        let truncated = Bytes::makei(partial.length(), i => {
          if i == 2 {
            (partial[2].to_int() | 0x02).to_byte()
          } else {
            partial[i]
          }
        })
        deep_ok(udp.send(truncated, pkt.address))
      })
      tg.spawn_bg(no_wait=true, () => {
        let conn = tcp.accept()
        defer conn.close()
        let len_bytes = conn.read_exactly(2)
        let len = (len_bytes[0].to_int() << 8) | len_bytes[1].to_int()
        let query = @Net.DnsMessage::decode(conn.read_exactly(len)[:])
        let full = deep_dns_answer(query, [A(answer)])
        conn.write(
          Bytes::makei(full.length() + 2, i => {
            if i == 0 {
              ((full.length() >> 8) & 0xFF).to_byte()
            } else if i == 1 {
              (full.length() & 0xFF).to_byte()
            } else {
              full[i - 2]
            }
          }),
        )
        ignore(conn.read())
      })
      assert_eq(deep_ok(resolver.resolve_a("big.example.test")), [answer])
    })
  })
}

///|
/// Poll `cond` until it holds instead of sleeping a fixed time and hoping it
/// does; `deadline_ms` (wall clock) is only a hang guard.
async fn net_wait_until(
  what : String,
  cond : () -> Bool,
  deadline_ms~ : Int64 = 10_000L,
) -> Unit {
  let start = @async.now()
  while !cond() {
    if @async.now() - start > deadline_ms {
      fail("timed out waiting for \{what}")
    }
    @async.sleep(1)
  }
}

///|
async test "Net/deep live WebSocket: with_connect keepalive closes a peer that stops answering pings" {
  let pings : Ref[Int32] = { val: 0, }
  deep_with_raw_ws_server(
    conn => {
      // A raw peer that reads frames but never answers a ping.
      while true {
        let frame = deep_read_frame(conn) catch { _ => break }
        if frame.opcode == 0x9 {
          pings.val = pings.val + 1
        }
      }
    },
    url => {
      let out = @Net.WebSocketConn::with_connect(
        url,
        options=@Net.WebSocketOptions::new(
          keepalive_interval=Some(@Concurrent.Duration::millis(100L)),
        ),
        conn => {
          // Without keepalive this recv would wait forever.
          ignore(conn.recv())
          Success(())
        },
      )
      assert_true(out is Failure(ReadError(_)))
      // The ping is on the wire; give a loaded server task time to read it
      // before the server is torn down.
      let mut spins = 0
      while pings.val < 1 && spins < 5000 {
        @async.sleep(1)
        spins = spins + 1
      }
    },
  )
  assert_true(pings.val >= 1)
}

///|
async test "Net/deep live WebSocket: connect bounds messages to 16 MiB by default" {
  let total = @Net.WS_DEFAULT_MAX_MESSAGE_SIZE + 65536
  deep_with_raw_ws_server(
    conn => {
      // binary frame header with a 64-bit length
      let hdr : Array[Byte] = [b'\x82', b'\x7F', 0, 0, 0, 0]
      hdr.push(((total >> 24) & 0xFF).to_byte())
      hdr.push(((total >> 16) & 0xFF).to_byte())
      hdr.push(((total >> 8) & 0xFF).to_byte())
      hdr.push((total & 0xFF).to_byte())
      let chunk = Bytes::make(65536, b'x')
      try {
        conn.write(Bytes::from_array(hdr[:])[:])
        let mut sent = 0
        while sent < total {
          conn.write(chunk[:])
          sent = sent + chunk.length()
        }
      } catch {
        // the client gave up on the message and closed: expected
        _ => ()
      }
    },
    url => {
      let conn = deep_ok(@Net.WebSocketConn::connect(url))
      defer conn.close()
      assert_true(conn.recv() is Failure(CloseError(code=1009, ..)))
      assert_true(conn.is_closed())
    },
  )
}
