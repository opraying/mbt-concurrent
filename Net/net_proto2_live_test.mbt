///|
fn[A, E] p2n_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
fn p2n_answer(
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
async test "proto2 live DNS UDP: transaction ids are unpredictable, not sequential" {
  let srv = p2n_ok(@Net.DatagramSocket::bind(host="127.0.0.1", port=0))
  defer srv.close()
  let resolver = @Net.DnsResolver::udp(
    @Net.SocketAddress::make("127.0.0.1", srv.local_address().port()),
    timeout=@Concurrent.Duration::seconds(10L),
  )
  let answer = @Net.Ipv4Address::parse("192.0.2.1")
  let ids : Array[Int32] = []
  let rounds = 8
  @async.with_timeout(30000, () => {
    @async.with_task_group(tg => {
      tg.spawn_bg(no_wait=true, () => {
        for _ in 0..<rounds {
          let pkt = p2n_ok(srv.receive(max_len=4096))
          let query = @Net.DnsMessage::decode(pkt.payload[:])
          ids.push(query.id.to_int())
          p2n_ok(srv.send(p2n_answer(query, [A(answer)]), pkt.address))
        }
      })
      for i in 0..<rounds {
        assert_eq(p2n_ok(resolver.resolve_a("r\{i}.example.test")), [answer])
      }
    })
  })
  assert_eq(ids.length(), rounds)
  // A sequential allocator yields id[i + 1] == id[i] + 1 every time; random
  // 16-bit ids do so with probability 2^-112 over 7 steps.
  let mut sequential = 0
  for i in 1..<rounds {
    if ids[i] == ((ids[i - 1] + 1) & 0xFFFF) {
      sequential = sequential + 1
    }
  }
  assert_true(sequential < rounds - 1)
  // and they are not all identical either
  assert_true(ids.iter().any(id => id != ids[0]))
}

///|
async test "proto2 live DNS UDP: a malformed datagram with the right id and source is skipped" {
  let srv = p2n_ok(@Net.DatagramSocket::bind(host="127.0.0.1", port=0))
  defer srv.close()
  let resolver = @Net.DnsResolver::udp(
    @Net.SocketAddress::make("127.0.0.1", srv.local_address().port()),
    timeout=@Concurrent.Duration::seconds(10L),
  )
  let real = @Net.Ipv4Address::parse("192.0.2.44")
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      tg.spawn_bg(no_wait=true, () => {
        let pkt = p2n_ok(srv.receive(max_len=4096))
        let query = @Net.DnsMessage::decode(pkt.payload[:])
        let good = p2n_answer(query, [A(real)])
        // Header claims a question + answer, body is cut short: it passes the
        // raw source/id/QR checks but cannot be decoded.
        let truncated = Bytes::makei(15, i => good[i])
        p2n_ok(srv.send(truncated, pkt.address))
        // An answer record whose RDLENGTH runs past the end of the packet.
        let bad_rdlen = Bytes::makei(good.length(), i => {
          if i == good.length() - 6 {
            b'\xFF'
          } else {
            good[i]
          }
        })
        p2n_ok(srv.send(bad_rdlen, pkt.address))
        p2n_ok(srv.send(good, pkt.address))
      })
      // before the fix the first undecodable datagram failed the lookup
      assert_eq(p2n_ok(resolver.resolve_a("skip.example.test")), [real])
    })
  })
}

///|
async test "proto2 live WebSocket: connect with trust over ws:// uses the explicit HTTP path" {
  deep_with_raw_ws_server(
    conn => {
      conn.write(deep_frame(0x81, b"hi"))
      let reply = deep_read_frame(conn)
      assert_eq(reply.opcode, 0x1)
      assert_true(reply.masked)
      assert_eq(reply.payload, b"ok")
    },
    url => {
      // trust is irrelevant for ws:// but must not break the handshake
      let conn = p2n_ok(
        @Net.WebSocketConn::connect(url, trust=NoVerification, headers=[
          ("X-Probe", "1"),
        ]),
      )
      defer conn.close()
      assert_eq(p2n_ok(conn.recv()), Some(Text("hi")))
      p2n_ok(conn.send_text("ok"))
      ignore(conn.recv())
    },
  )
}

///|
async test "proto2 live WebSocket: connect with trust over wss:// to a non-TLS peer fails cleanly" {
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
      let port = server.local_addr().port
      tg.spawn_bg(no_wait=true, () => {
        defer server.close()
        let conn = server.accept()
        defer conn.close()
        // Not a TLS ServerHello: the client handshake must fail, not hang.
        conn.write(b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
        ignore(conn.read())
      })
      let out = @Net.WebSocketConn::connect(
        "wss://127.0.0.1:\{port}/",
        trust=NoVerification,
        timeout=@Concurrent.Duration::seconds(10L),
      )
      assert_true(out is Failure(OpenError(_) | UpgradeError(_)))
    })
  })
}

///|
async test "proto2 live SocketServer: close alone stops run (listener close does not wake accept)" {
  let server = p2n_ok(@Net.SocketServer::listen(host="127.0.0.1", port=0))
  let port = server.address().port
  let scope = @Async.AsyncScope::new()
  let served : Ref[Int32] = { val: 0, }
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      let run_task = tg.spawn(() => {
        server.run(
          async fn(sock, _scope) {
            served.val = served.val + 1
            ignore(sock.write_string("hi"))
            ignore(sock.end())
          },
          scope,
        )
      })
      let client = p2n_ok(@Net.Socket::connect("127.0.0.1", port))
      assert_eq(p2n_ok(client.read_string()), Some("hi"))
      client.close()
      // before the fix run stayed blocked in accept forever
      server.close()
      assert_true(run_task.wait() is Success(_))
      assert_eq(served.val, 1)
    })
  })
}

///|
async test "proto2 live SocketServer: closing the run scope stops the server and max_connections is honoured" {
  let server = p2n_ok(
    @Net.SocketServer::listen(host="127.0.0.1", port=0, max_connections=1),
  )
  let port = server.address().port
  let scope = @Async.AsyncScope::new()
  let active : Ref[Int32] = { val: 0, }
  let peak : Ref[Int32] = { val: 0, }
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      let run_task = tg.spawn(() => {
        server.run(
          async fn(sock, _scope) {
            active.val = active.val + 1
            if active.val > peak.val {
              peak.val = active.val
            }
            @async.sleep(30)
            ignore(sock.write_string("x"))
            active.val = active.val - 1
            ignore(sock.end())
          },
          scope,
        )
      })
      let clients = []
      for _ in 0..<3 {
        clients.push(p2n_ok(@Net.Socket::connect("127.0.0.1", port)))
      }
      for c in clients {
        assert_eq(p2n_ok(c.read_string()), Some("x"))
        c.close()
      }
      assert_eq(peak.val, 1)
      ignore(scope.close_sequential(Succeeded, 5000))
      assert_true(run_task.wait() is Success(_))
    })
  })
}

///|
/// A read that is pending when `close()` is called must end, not hang.
/// Closing a core/async socket does not wake a pending read
/// (docs/UPSTREAM_ISSUES.md#u1).
async fn p2n_read_after_close(sock : @Net.Socket) -> Unit {
  @async.with_task_group(tg => {
    let reader = tg.spawn(() => sock.read())
    // let the reader block in read()
    for _ in 0..<8 {
      @async.pause()
    }
    sock.close()
    assert_true(reader.wait() is Success(None))
    assert_true(sock.is_closed())
    assert_true(sock.read() is Success(None))
  })
}

///|
async test "proto2 live Socket: close wakes a pending read on a client socket" {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port.to_int()
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      tg.spawn_bg(no_wait=true, () => {
        defer server.close()
        let conn = server.accept()
        defer conn.close()
        // never writes: the client's read can only end through close
        while conn.read() is Some(_) {

        }
      })
      let client = p2n_ok(@Net.Socket::connect("127.0.0.1", port))
      p2n_read_after_close(client)
    })
  })
}

///|
async test "proto2 live SocketServer: closing a served socket wakes the handler's pending read" {
  let server = p2n_ok(@Net.SocketServer::listen(host="127.0.0.1", port=0))
  let port = server.address().port
  let scope = @Async.AsyncScope::new()
  let woke : @Async.Deferred[Bool, Unit] = @Async.Deferred::new()
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      tg.spawn_bg(no_wait=true, () => {
        ignore(
          server.run(
            async fn(sock, _scope) {
              ignore(
                woke.succeed(
                  try {
                    p2n_read_after_close(sock)
                    true
                  } catch {
                    _ => false
                  },
                ),
              )
            },
            scope,
          ),
        )
      })
      let client = p2n_ok(@Net.Socket::connect("127.0.0.1", port))
      defer client.close()
      assert_true(woke.wait() is ExitSuccess(true))
      server.close()
    })
  })
}

///|
async test "proto2 live DatagramSocket: close wakes a pending receive" {
  let sock = p2n_ok(@Net.DatagramSocket::bind(host="127.0.0.1", port=0))
  @async.with_timeout(20000, () => {
    @async.with_task_group(tg => {
      let receiver = tg.spawn(() => sock.receive())
      for _ in 0..<8 {
        @async.pause()
      }
      sock.close()
      assert_true(receiver.wait() is Failure(DatagramClosedError(_)))
    })
  })
}
