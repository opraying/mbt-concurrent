///|
fn hex_to_bytes(s : String) -> Bytes {
  let digit = (c : Int32) => if c >= 'a' { c - 'a' + 10 } else { c - '0' }
  let out = FixedArray::make(s.length() / 2, b'\x00')
  for i in 0..<(s.length() / 2) {
    out[i] = (digit(s.code_unit_at(2 * i).to_int()) * 16 +
    digit(s.code_unit_at(2 * i + 1).to_int())).to_byte()
  }
  Bytes::from_array(out[:])
}

///|
/// The server end of an in-memory socket pair.
struct FakeServer {
  sock : @Net.Socket
  buf : Array[Byte]
}

///|
async fn FakeServer::fill(self : FakeServer, n : Int32) -> Bool {
  while self.buf.length() < n {
    match self.sock.read() {
      Success(Some(chunk)) => self.buf.push_iter(chunk.iter())
      _ => return false
    }
  }
  true
}

///|
async fn FakeServer::read_exact(self : FakeServer, n : Int32) -> Bytes {
  if !self.fill(n) {
    fail("client closed before sending \{n} bytes")
  }
  let out = Bytes::from_array(self.buf[:n])
  let rest = self.buf[n:].to_owned()
  self.buf.clear()
  self.buf.push_iter(rest.iter())
  out
}

///|
fn be32(b : Bytes, off : Int32) -> Int32 {
  (b[off].to_int() << 24) |
  (b[off + 1].to_int() << 16) |
  (b[off + 2].to_int() << 8) |
  b[off + 3].to_int()
}

///|
async fn FakeServer::read_startup(self : FakeServer) -> Bytes {
  let len = be32(self.read_exact(4), 0)
  self.read_exact(len - 4)
}

///|
async fn FakeServer::read_message(self : FakeServer) -> (Byte, Bytes) {
  let head = self.read_exact(5)
  (head[0], self.read_exact(be32(head, 1) - 4))
}

///|
/// Whether the client closed (or sent nothing more).
async fn FakeServer::client_closed(self : FakeServer) -> Bool {
  !self.fill(self.buf.length() + 1)
}

///|
async fn FakeServer::send(self : FakeServer, b : Bytes) -> Unit {
  ignore(self.sock.write(b))
}

///|
fn backend(tag : Char, body : Bytes) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_byte(tag.to_int().to_byte())
  buf.write_int_be(body.length() + 4)
  buf.write_bytesview(body)
  buf.to_bytes()
}

///|
fn auth_msg(code : Int32, extra~ : Bytes = b"") -> Bytes {
  let body = @buffer.Buffer()
  body.write_int_be(code)
  body.write_bytesview(extra)
  backend('R', body.to_bytes())
}

///|
fn ready_msgs() -> Bytes {
  let k = @buffer.Buffer()
  k.write_int_be(4242)
  k.write_int_be(77)
  let buf = @buffer.Buffer()
  buf.write_bytesview(backend('K', k.to_bytes()))
  buf.write_bytesview(backend('Z', b"I"))
  buf.to_bytes()
}

///|
/// Runs `client` against `server` over an in-memory socket pair.
async fn[A] with_fake_server(
  server : async (FakeServer) -> Unit,
  client : async (@SqlPg.PgTransport) -> A,
) -> A {
  let (client_sock, server_sock) = @Net.Socket::pair()
  let transport : @SqlPg.PgTransport = _ => {
    Success({ socket: client_sock, tls: false, channel_binding: None, })
  }
  let result : Ref[A?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      server({ sock: server_sock, buf: [], })
      server_sock.close()
    })
    result.val = Some(client(transport))
  })
  result.val.unwrap()
}

///|
fn fake_config(
  f~ : (@SqlPg.PgConfig) -> @SqlPg.PgConfig = c => c,
) -> @SqlPg.PgConfig {
  f(@SqlPg.PgConfig::make(password="secret", ssl_mode=Disable))
}

///|
async test "replays the captured postgres:17 session byte for byte" {
  let steps = captured_transcript()
  let log = with_fake_server(
    server => {
      for i, step in steps {
        let bytes = hex_to_bytes(step.1)
        if step.0 == 'S' {
          server.send(bytes)
        } else {
          let got = server.read_exact(bytes.length())
          if got != bytes {
            fail("client bytes differ from the capture at step \{i}")
          }
        }
      }
      assert_true(server.client_closed())
    },
    transport => {
      let conn = match
        @SqlPg.PgConnection::connect(
          transcript_config(),
          transport~,
          random=@Crypto.SecureRandom::deterministic(seed=1UL),
        ) {
        Success(c) => c
        Failure(e) => fail("connect: \{e}")
        _ => fail("connect")
      }
      assert_eq(conn.process_id() > 0, true)
      assert_eq(
        conn.parameter("server_version").map(v => v.has_prefix("17")),
        Some(true),
      )
      transcript_scenario(conn)
    },
  )
  assert_eq(log, captured_log())
}

///|
async test "cleartext and MD5 password requests fail unless explicitly allowed" {
  for code in [3, 5] {
    let res = with_fake_server(
      server => {
        let _ = server.read_startup()
        server.send(
          auth_msg(
            code,
            extra=if code == 5 { b"\x01\x02\x03\x04" } else { b"" },
          ),
        )
        // The password is never sent.
        assert_true(server.client_closed())
      },
      transport => @SqlPg.PgConnection::connect(fake_config(), transport~),
    )
    match res {
      Failure(e) => {
        inspect(e.reason().tag(), content="AuthenticationError")
        assert_true(e.message().contains("allow_"))
      }
      _ => fail("expected the password request to be refused")
    }
  }
}

///|
async test "opt-in cleartext and MD5 send the expected password messages" {
  let cleartext = with_fake_server(
    server => {
      let startup = server.read_startup()
      // Protocol 3.0 and the driver-owned parameters.
      assert_eq(be32(startup, 0), 196608)
      server.send(auth_msg(3))
      let (tag, body) = server.read_message()
      assert_eq(tag, b'p')
      assert_eq(body, b"secret\x00")
      server.send(auth_msg(0))
      server.send(ready_msgs())
      let (t, _) = server.read_message()
      assert_eq(t, b'X')
    },
    transport => {
      match
        @SqlPg.PgConnection::connect(
          fake_config(f=c => { ..c, allow_cleartext_password: true, }),
          transport~,
        ) {
        Success(conn) => {
          let pid = conn.process_id()
          conn.close()
          pid
        }
        _ => -1
      }
    },
  )
  assert_eq(cleartext, 4242)
  let md5 = with_fake_server(
    server => {
      let _ = server.read_startup()
      server.send(auth_msg(5, extra=b"\x01\x02\x03\x04"))
      let (_, body) = server.read_message()
      let expected = @SqlPg.md5_password(
        "postgres", "secret", b"\x01\x02\x03\x04",
      )
      assert_eq(body, @utf8.encode(expected + "\u{0}"))
      server.send(auth_msg(0))
      server.send(ready_msgs())
    },
    transport => {
      @SqlPg.PgConnection::connect(
        fake_config(f=c => { ..c, allow_md5_password: true, }),
        transport~,
      )
      is Success(_)
    },
  )
  assert_true(md5)
}

///|
async test "a server that skips the SCRAM proof, or authenticates without channel binding when required, is rejected" {
  let skipped = with_fake_server(
    server => {
      let _ = server.read_startup()
      server.send(auth_msg(10, extra=b"SCRAM-SHA-256\x00\x00"))
      let _ = server.read_message()
      server.send(auth_msg(0))
      ignore(server.client_closed())
    },
    transport => @SqlPg.PgConnection::connect(fake_config(), transport~),
  )
  match skipped {
    Failure(e) => assert_true(e.message().contains("without proving"))
    _ => fail("expected rejection")
  }
  let trust = with_fake_server(
    server => {
      let _ = server.read_startup()
      server.send(auth_msg(0))
      ignore(server.client_closed())
    },
    transport => {
      @SqlPg.PgConnection::connect(
        fake_config(f=c => { ..c, channel_binding: RequireChannelBinding, }),
        transport~,
      )
    },
  )
  match trust {
    Failure(e) => assert_true(e.message().contains("channel binding"))
    _ => fail("expected rejection")
  }
  let gss = with_fake_server(
    server => {
      let _ = server.read_startup()
      server.send(auth_msg(7))
      ignore(server.client_closed())
    },
    transport => @SqlPg.PgConnection::connect(fake_config(), transport~),
  )
  assert_true(gss is Failure(_))
}

///|
async test "startup errors are classified; oversized messages are refused" {
  let denied = with_fake_server(
    server => {
      let _ = server.read_startup()
      server.send(
        backend(
          'E', b"SFATAL\x00C28P01\x00Mpassword authentication failed for user \"postgres\"\x00\x00",
        ),
      )
      ignore(server.client_closed())
    },
    transport => @SqlPg.PgConnection::connect(fake_config(), transport~),
  )
  match denied {
    Failure(e) => {
      inspect(e.reason().tag(), content="AuthenticationError")
      assert_eq(e.reason().info().field("severity"), Some("FATAL"))
      assert_eq(e.reason().info().code, Some("28P01"))
    }
    _ => fail("expected an authentication error")
  }
  let huge = with_fake_server(
    server => {
      let _ = server.read_startup()
      // A DataRow header claiming 1 GiB.
      server.send(b"D\x40\x00\x00\x00")
      ignore(server.client_closed())
    },
    transport => @SqlPg.PgConnection::connect(fake_config(), transport~),
  )
  match huge {
    Failure(e) => assert_true(e.message().contains("max_message_size"))
    _ => fail("expected the message size limit")
  }
}

///|
async test "an interrupted query sends a CancelRequest on a side connection" {
  // Two in-memory connections: the session, then the cancel side channel.
  let (c1, s1) = @Net.Socket::pair()
  let (c2, s2) = @Net.Socket::pair()
  let opened : Ref[Int32] = { val: 0, }
  let transport : @SqlPg.PgTransport = _ => {
    opened.val += 1
    Success({
      socket: if opened.val == 1 {
        c1
      } else {
        c2
      },
      tls: false,
      channel_binding: None,
    })
  }
  let cancel_body : Ref[Bytes?] = { val: None, }
  let started = @Async.Latch::new()
  let result : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let server : FakeServer = { sock: s1, buf: [], }
      let _ = server.read_startup()
      server.send(auth_msg(0))
      server.send(ready_msgs())
      // Simple query: never answer.
      let _ = server.read_message()
      ignore(started.open())
      ignore(server.client_closed())
    })
    group.spawn_bg(() => {
      let side : FakeServer = { sock: s2, buf: [], }
      cancel_body.val = Some(side.read_startup())
      s2.close()
    })
    let conn = match @SqlPg.PgConnection::connect(fake_config(), transport~) {
      Success(c) => c
      _ => fail("connect")
    }
    let task = group.spawn(allow_failure=true, () => {
      ignore(conn.execute("SELECT pg_sleep(100)", [], prepared=false))
    })
    ignore(started.wait())
    task.cancel()
    ignore(task.wait()) catch {
      _ => ()
    }
    result.val = !conn.is_open()
  })
  assert_true(result.val)
  // CancelRequest: code 80877102, pid 4242, secret 77.
  guard cancel_body.val is Some(body) else { fail("no cancel request") }
  assert_eq(be32(body, 0), 80877102)
  assert_eq(be32(body, 4), 4242)
  assert_eq(be32(body, 8), 77)
}
