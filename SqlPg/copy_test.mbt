// Hermetic protocol tests for COPY, text values, batches and the client layers: each
// test scripts the server side of a session over an in-memory socket pair and checks
// the exact frontend messages the driver sends.

///|
fn msg_row_description(fields : Array[(String, Int32)]) -> Bytes {
  let b = @buffer.Buffer()
  b.write_byte(0x00)
  b.write_byte(fields.length().to_byte())
  for f in fields {
    b.write_bytes(@utf8.encode(f.0))
    b.write_byte(0x00)
    b.write_int_be(0)
    b.write_byte(0x00)
    b.write_byte(0x00)
    b.write_int_be(f.1)
    b.write_byte(0xff)
    b.write_byte(0xff)
    b.write_int_be(-1)
    b.write_byte(0x00)
    b.write_byte(0x00)
  }
  backend('T', b.to_bytes())
}

///|
fn msg_data_row(values : Array[String?]) -> Bytes {
  msg_data_row_bytes(values.map(v => v.map(s => @utf8.encode(s))))
}

///|
fn msg_data_row_bytes(values : Array[Bytes?]) -> Bytes {
  let b = @buffer.Buffer()
  b.write_byte(0x00)
  b.write_byte(values.length().to_byte())
  for v in values {
    match v {
      None => b.write_int_be(-1)
      Some(bytes) => {
        b.write_int_be(bytes.length())
        b.write_bytes(bytes)
      }
    }
  }
  backend('D', b.to_bytes())
}

///|
fn msg_complete(tag : String) -> Bytes {
  backend('C', @utf8.encode(tag + "\u{0}"))
}

///|
fn msg_ready(status : Char) -> Bytes {
  backend('Z', @utf8.encode(status.to_string()))
}

///|
fn msg_error(code : String, message : String) -> Bytes {
  backend('E', @utf8.encode("SERROR\u{0}C\{code}\u{0}M\{message}\u{0}\u{0}"))
}

///|
/// A CopyInResponse (`tag` 'G') or CopyOutResponse ('H') in text format.
fn msg_copy_response(tag : Char, columns : Int32) -> Bytes {
  let b = @buffer.Buffer()
  b.write_byte(0x00)
  b.write_byte(0x00)
  b.write_byte(columns.to_byte())
  for _ in 0..<columns {
    b.write_byte(0x00)
    b.write_byte(0x00)
  }
  backend(tag, b.to_bytes())
}

///|
fn msg_copy_data(data : Bytes) -> Bytes {
  backend('d', data)
}

///|
async fn FakeServer::accept(self : FakeServer) -> Unit {
  let _ = self.read_startup()
  self.send(auth_msg(0))
  self.send(ready_msgs())
}

///|
/// Reads one frontend message and checks its type.
async fn FakeServer::expect(self : FakeServer, tag : Char) -> Bytes {
  let (t, body) = self.read_message()
  if t != tag.to_int().to_byte() {
    fail("expected message \{tag}, got \{t.to_char()}")
  }
  body
}

///|
async fn connect_fake(
  transport : @SqlPg.PgTransport,
  f~ : (@SqlPg.PgConfig) -> @SqlPg.PgConfig = c => c,
) -> @SqlPg.PgConnection {
  match @SqlPg.PgConnection::connect(fake_config(f~), transport~) {
    Success(c) => c
    Failure(e) => fail("connect: \{e}")
    _ => fail("connect")
  }
}

///|
fn copy_body(body : Bytes) -> String {
  @utf8.decode_lossy(body)
}

///|
test "COPY messages have the documented layout" {
  assert_eq(@SqlPg.encode_copy_data(b"ab"), b"d\x00\x00\x00\x06ab")
  assert_eq(@SqlPg.encode_copy_done(), b"c\x00\x00\x00\x04")
  assert_eq(@SqlPg.encode_copy_fail("no"), b"f\x00\x00\x00\x07no\x00")
  assert_eq(
    @SqlPg.decode_message(b'G', b"\x00\x00\x02\x00\x00\x00\x00"),
    CopyInResponse(format=0, columns=[0, 0]),
  )
  assert_eq(
    @SqlPg.decode_message(b'H', b"\x01\x00\x01\x00\x01"),
    CopyOutResponse(format=1, columns=[1]),
  )
  assert_eq(
    @SqlPg.decode_message(b'W', b"\x00\x00\x00"),
    CopyBothResponse(format=0, columns=[]),
  )
  assert_true(
    raises(() => ignore(@SqlPg.decode_message(b'G', b"\x00\x00\x02\x00\x00"))),
  )
}

///|
test "COPY text rows encode and parse every escape" {
  let row : Array[@Sql.SqlValue] = [
    Int(1L),
    Text("tab\there\nnew\\slash\rcr"),
    Null,
    Text("\\N"),
    Bool(true),
    Text(""),
  ]
  let line = @SqlPg.encode_copy_text_row(row)
  assert_eq(line, b"1\ttab\\there\\nnew\\\\slash\\rcr\t\\N\t\\\\N\tt\t\n")
  assert_eq(@SqlPg.parse_copy_text_row(line), [
    Some("1"),
    Some("tab\there\nnew\\slash\rcr"),
    None,
    Some("\\N"),
    Some("t"),
    Some(""),
  ])
  // Octal, hex and the other single-letter escapes.
  assert_eq(@SqlPg.parse_copy_text_row(b"\\101\\x42\\b\\f\\v\\q\r\n"), [
    Some("AB\u{8}\u{c}\u{b}q"),
  ])
  assert_eq(@SqlPg.parse_copy_text_row(b"\n"), [Some("")])
  assert_eq(@SqlPg.parse_copy_text_row(b"a\\Nb"), [Some("aNb")])
  assert_true(raises(() => ignore(@SqlPg.parse_copy_text_row(b"a\\"))))
  assert_eq(@SqlPg.parse_copy_text_row(b"\\Nx\t\\N"), [Some("Nx"), None])
  assert_true(raises(() => ignore(@SqlPg.parse_copy_text_row(b"\\377"))))
}

///|
async test "copy_from splits chunks into CopyData messages and returns the row count" {
  let got = with_fake_server(
    server => {
      server.accept()
      assert_eq(copy_body(server.expect('Q')), "COPY t FROM STDIN\u{0}")
      server.send(msg_copy_response('G', 1))
      // copy_chunk_size is 4: "1\n2\n3\n" arrives as "1\n2\n" and "3\n".
      assert_eq(server.expect('d'), b"1\n2\n")
      assert_eq(server.expect('d'), b"3\n")
      assert_eq(server.expect('d'), b"4\n")
      let _ = server.expect('c')
      server.send(msg_complete("COPY 4"))
      server.send(msg_ready('I'))
      let _ = server.expect('X')
    },
    transport => {
      let conn = connect_fake(transport, f=c => { ..c, copy_chunk_size: 4, })
      let n = conn.copy_from(
        "COPY t FROM STDIN",
        @Stream.Stream::from_arrays([[b"1\n2\n3\n", b""], [b"4\n"]]),
      )
      let open = conn.is_open()
      conn.close()
      (n, open)
    },
  )
  assert_true(got.0 is Success(4L))
  assert_true(got.1)
}

///|
async test "a failing COPY source sends CopyFail and keeps the session usable" {
  let got = with_fake_server(
    server => {
      server.accept()
      let _ = server.expect('Q')
      server.send(msg_copy_response('G', 1))
      assert_eq(server.expect('d'), b"1\n")
      let reason = copy_body(server.expect('f'))
      assert_true(reason.contains("source failed"))
      assert_true(reason.contains("boom"))
      server.send(msg_error("57014", "COPY from stdin failed"))
      server.send(msg_ready('I'))
      let _ = server.expect('X')
    },
    transport => {
      let conn = connect_fake(transport)
      let source : @Stream.Stream[Bytes, @Sql.SqlError] = @Stream.Stream::succeed(
        b"1\n",
      ).concat(@Stream.Stream::fail(@Sql.SqlError::unknown("boom")))
      let res = conn.copy_from("COPY t FROM STDIN", source)
      let open = conn.is_open()
      conn.close()
      (res, open)
    },
  )
  match got.0 {
    Failure(e) => assert_eq(e.message(), "boom")
    _ => fail("expected the source's error")
  }
  assert_true(got.1)
}

///|
async test "COPY FROM STDIN over max_copy_bytes is aborted with CopyFail" {
  let got = with_fake_server(
    server => {
      server.accept()
      let _ = server.expect('Q')
      server.send(msg_copy_response('G', 1))
      assert_eq(server.expect('d'), b"12345\n")
      assert_true(copy_body(server.expect('f')).contains("max_copy_bytes"))
      server.send(msg_error("57014", "COPY from stdin failed"))
      server.send(msg_ready('I'))
      let _ = server.expect('X')
    },
    transport => {
      let conn = connect_fake(transport, f=c => {
        ..c,
        max_copy_bytes: Some(8L),
      })
      let res = conn.copy_from(
        "COPY t FROM STDIN",
        @Stream.Stream::from_arrays([[b"12345\n"], [b"67890\n"]]),
      )
      conn.close()
      res
    },
  )
  match got {
    Failure(e) => assert_true(e.message().contains("max_copy_bytes (8)"))
    _ => fail("expected the byte limit")
  }
}

///|
async test "an interrupted copy_from sends CopyFail instead of dropping the session" {
  let (c1, s1) = @Net.Socket::pair()
  let transport : @SqlPg.PgTransport = _ => {
    Success({ socket: c1, tls: false, channel_binding: None, })
  }
  let streaming = @Async.Latch::new()
  let reason : Ref[String] = { val: "", }
  let open : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let server : FakeServer = { sock: s1, buf: [], }
      server.accept()
      let _ = server.expect('Q')
      server.send(msg_copy_response('G', 1))
      assert_eq(server.expect('d'), b"1\n")
      ignore(streaming.open())
      reason.val = copy_body(server.expect('f'))
      server.send(msg_error("57014", "COPY from stdin failed"))
      server.send(msg_ready('I'))
      let _ = server.expect('X')
      s1.close()
    })
    let conn = connect_fake(transport)
    let task = group.spawn(allow_failure=true, () => {
      // The source never ends: only the interruption stops the COPY.
      let source : @Stream.Stream[Bytes, @Sql.SqlError] = @Stream.Stream::succeed(
        b"1\n",
      ).concat(@Stream.Stream::never())
      ignore(conn.copy_from("COPY t FROM STDIN", source))
    })
    ignore(streaming.wait())
    task.cancel()
    ignore(task.wait()) catch {
      _ => ()
    }
    open.val = conn.is_open() && conn.transaction_status() == b'I'
    conn.close()
  })
  assert_true(reason.val.contains("interrupted"))
  assert_true(open.val)
}

///|
async test "copy_to streams CopyData rows and leaves the session ready" {
  let got = with_fake_server(
    server => {
      server.accept()
      assert_eq(copy_body(server.expect('Q')), "COPY t TO STDOUT\u{0}")
      server.send(msg_copy_response('H', 2))
      server.send(msg_copy_data(b"1\ta\n"))
      server.send(msg_copy_data(b"2\t\\N\n"))
      server.send(msg_copy_data(b"3\tc\\td\n"))
      server.send(backend('c', b""))
      server.send(msg_complete("COPY 3"))
      server.send(msg_ready('I'))
      // The session is still usable afterwards.
      let _ = server.expect('Q')
      server.send(msg_complete("SET"))
      server.send(msg_ready('I'))
      let _ = server.expect('X')
    },
    transport => {
      let conn = connect_fake(transport)
      let rows = conn
        .copy_to("COPY t TO STDOUT")
        .map_array_async(lines => {
          Success(
            lines.map(l => @SqlPg.parse_copy_text_row(l) catch { _ => [] }),
          )
        })
        .run_collect()
      let after = conn.execute("SET x = 1", [], prepared=false)
      conn.close()
      (rows, after)
    },
  )
  match got.0 {
    Success(rows) =>
      assert_eq(rows, [
        [Some("1"), Some("a")],
        [Some("2"), None],
        [Some("3"), Some("c\td")],
      ])
    _ => fail("expected the copied rows")
  }
  assert_true(got.1 is Success(_))
}

///|
async test "abandoning copy_to early cancels the COPY and drains the session" {
  // The session, then the CancelRequest side connection.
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
  let cancelled = @Async.Latch::new()
  let cancel_body : Ref[Bytes] = { val: b"", }
  let result : Ref[(Array[Bytes], Bool)] = { val: ([], false), }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let server : FakeServer = { sock: s1, buf: [], }
      server.accept()
      let _ = server.expect('Q')
      server.send(msg_copy_response('H', 1))
      server.send(msg_copy_data(b"1\n"))
      // Keep the COPY running until the client cancels it.
      ignore(cancelled.wait())
      server.send(msg_copy_data(b"2\n"))
      server.send(msg_error("57014", "canceling statement due to user request"))
      server.send(msg_ready('I'))
      let _ = server.expect('X')
      s1.close()
    })
    group.spawn_bg(() => {
      let side : FakeServer = { sock: s2, buf: [], }
      cancel_body.val = side.read_startup()
      ignore(cancelled.open())
      s2.close()
    })
    let conn = connect_fake(transport)
    let first = conn.copy_to("COPY t TO STDOUT").take(1).run_collect()
    result.val = (
      match first {
        Success(rows) => rows
        _ => []
      },
      conn.is_open() && conn.transaction_status() == b'I',
    )
    conn.close()
  })
  assert_eq(result.val.0, [b"1\n"])
  assert_true(result.val.1)
  assert_eq(be32(cancel_body.val, 0), 80877102)
}

///|
async test "COPY calls reject statements that are not the expected COPY" {
  let got = with_fake_server(
    server => {
      server.accept()
      // copy_to on a SELECT: the rows are drained.
      let _ = server.expect('Q')
      server.send(msg_row_description([("x", 23)]))
      server.send(msg_data_row([Some("1")]))
      server.send(msg_complete("SELECT 1"))
      server.send(msg_ready('I'))
      // copy_to on COPY FROM STDIN: aborted with CopyFail.
      let _ = server.expect('Q')
      server.send(msg_copy_response('G', 1))
      let _ = server.expect('f')
      server.send(msg_error("57014", "COPY from stdin failed"))
      server.send(msg_ready('I'))
      // copy_from on a statement that fails.
      let _ = server.expect('Q')
      server.send(msg_error("42P01", "relation \"nope\" does not exist"))
      server.send(msg_ready('I'))
      let _ = server.expect('X')
    },
    transport => {
      let conn = connect_fake(transport)
      let a = conn.copy_to("SELECT 1").run_collect()
      let b = conn.copy_to("COPY t FROM STDIN").run_collect()
      let c = conn.copy_from("COPY nope FROM STDIN", @Stream.Stream::empty())
      let open = conn.is_open()
      conn.close()
      (a, b, c, open)
    },
  )
  match got.0 {
    Failure(e) => assert_true(e.message().contains("not a COPY ... TO STDOUT"))
    _ => fail("expected a mismatch")
  }
  assert_true(got.1 is Failure(_))
  match got.2 {
    Failure(e) => assert_eq(e.reason().info().code, Some("42P01"))
    _ => fail("expected the server error")
  }
  assert_true(got.3)
}

///|
async test "query_text_values and execute_batch pipeline extended-query messages" {
  let got = with_fake_server(
    server => {
      server.accept()
      // query_text_values: Parse, Bind (text results), Describe portal, Execute, Sync.
      let parse = server.expect('P')
      assert_eq(copy_body(parse), "\u{0}SELECT $1::int4 AS n\u{0}\u{0}\u{0}")
      let bind = server.expect('B')
      assert_eq(bind, b"\x00\x00\x00\x00\x00\x01\x00\x00\x00\x017\x00\x00")
      assert_eq(server.expect('D'), b"P\x00")
      let _ = server.expect('E')
      let _ = server.expect('S')
      server.send(backend('1', b""))
      server.send(backend('2', b""))
      server.send(msg_row_description([("n", 23)]))
      server.send(msg_data_row([Some("7")]))
      server.send(msg_complete("SELECT 1"))
      server.send(msg_ready('I'))
      // execute_batch: two statements, one Sync.
      for _ in 0..<2 {
        let _ = server.expect('P')
        let _ = server.expect('B')
        let _ = server.expect('D')
        let _ = server.expect('E')
      }
      let _ = server.expect('S')
      server.send(backend('1', b""))
      server.send(backend('2', b""))
      server.send(backend('n', b""))
      server.send(msg_complete("INSERT 0 2"))
      server.send(backend('1', b""))
      server.send(backend('2', b""))
      server.send(msg_row_description([("a", 23), ("b", 25)]))
      server.send(msg_data_row([Some("1"), None]))
      server.send(msg_complete("SELECT 1"))
      server.send(msg_ready('I'))
      let _ = server.expect('X')
    },
    transport => {
      let conn = connect_fake(transport)
      let text = conn.query_text_values("SELECT $1::int4 AS n", [Int(7L)])
      let batch = conn.execute_batch([
        ("INSERT INTO t VALUES (1), (2)", []),
        ("SELECT 1 AS a, NULL::text AS b", []),
      ])
      conn.close()
      (text, batch)
    },
  )
  match got.0 {
    Success(r) => {
      assert_eq(r.command, "SELECT")
      assert_eq(r.fields, [{ name: "n", type_id: 23, }])
      assert_eq(r.values, [[Some("7")]])
    }
    _ => fail("expected text values")
  }
  match got.1 {
    Success(results) => {
      assert_eq(results.length(), 2)
      assert_eq(results[0].rows_affected, 2L)
      assert_eq(results[1].values(), [[Int(1L), Null]])
    }
    _ => fail("expected batch results")
  }
}

///|
async test "prepare=false runs statements on the unnamed statement" {
  let got = with_fake_server(
    server => {
      server.accept()
      let parse = server.expect('P')
      // Unnamed statement: the name is empty.
      assert_eq(parse[0], b'\x00')
      let _ = server.expect('D')
      let _ = server.expect('S')
      server.send(backend('1', b""))
      server.send(backend('t', b"\x00\x00"))
      server.send(msg_row_description([("one", 23)]))
      server.send(msg_ready('I'))
      let bind = server.expect('B')
      assert_eq(bind[0], b'\x00')
      assert_eq(bind[1], b'\x00')
      let _ = server.expect('E')
      let _ = server.expect('S')
      server.send(backend('2', b""))
      // Prepared results ask for int4 in binary.
      server.send(msg_data_row_bytes([Some(b"\x00\x00\x00\x01")]))
      server.send(msg_complete("SELECT 1"))
      server.send(msg_ready('I'))
      let _ = server.expect('X')
    },
    transport => {
      let conn = connect_fake(transport, f=c => { ..c, prepare: false, })
      let r = conn.execute("SELECT 1 AS one", [])
      conn.close()
      r
    },
  )
  match got {
    Success(r) => assert_eq(r.values(), [[Int(1L)]])
    _ => fail("expected a result")
  }
}

///|
/// Answers the `SELECT 1` that `PgClient::scoped` runs (prepared: Parse/Describe/Sync,
/// then Bind/Execute/Sync).
async fn FakeServer::answer_select_one(self : FakeServer) -> Unit {
  let _ = self.expect('P')
  let _ = self.expect('D')
  let _ = self.expect('S')
  self.send(backend('1', b""))
  self.send(backend('t', b"\x00\x00"))
  self.send(msg_row_description([("?column?", 23)]))
  self.send(msg_ready('I'))
  let _ = self.expect('B')
  let _ = self.expect('E')
  let _ = self.expect('S')
  self.send(backend('2', b""))
  self.send(msg_data_row_bytes([Some(b"\x00\x00\x00\x01")]))
  self.send(msg_complete("SELECT 1"))
  self.send(msg_ready('I'))
}

///|
async test "PgClient::layer provides PgClient and SqlClient and closes the pool with its scope" {
  let terminated : Ref[Bool] = { val: false, }
  with_fake_server(
    server => {
      server.accept()
      server.answer_select_one()
      // Releasing the layer shuts the pool down.
      let (t, _) = server.read_message()
      terminated.val = t == b'X'
    },
    transport => {
      let scope = @Async.AsyncScope::new()
      let layer = @SqlPg.PgClient::layer(fake_config(), transport~)
      match layer.build_scoped(scope) {
        ExitSuccess(ctx) => {
          guard ctx.get(@SqlPg.PgClient::tag()) is Some(pg) else {
            fail("no PgClient")
          }
          guard ctx.get(@Sql.SqlClient::tag()) is Some(sql) else {
            fail("no SqlClient")
          }
          assert_eq(sql.driver(), "pg")
          assert_eq(pg.sql().dialect(), Pg)
          assert_eq(pg.stats().total_created, 1)
        }
        ExitFailure(cause) => fail("layer failed: \{cause}")
      }
      ignore(scope.close_sequential(Succeeded, 5000))
    },
  )
  assert_true(terminated.val)
}

///|
test "PgConfig::config reads a URL, overrides fields and rejects bad values" {
  let provider = @Config.ConfigProvider::from_map({
    "DATABASE_URL": "postgres://app:s3cret@db.internal:6543/main?sslmode=require",
    "PG_POOL": "4",
    "PG_TIMEOUT": "250 millis",
    "PG_HOST": "override",
    "BAD_SSL": "sometimes",
  })
  let config = @SqlPg.PgConfig::config(
    url=@Config.Config::redacted("DATABASE_URL"),
    host=@Config.Config::string("PG_HOST"),
    max_connections=@Config.Config::int("PG_POOL"),
    acquire_timeout=@Config.Config::duration("PG_TIMEOUT"),
  )
  match config.load(provider) {
    Ok(c) => {
      assert_eq(c.user, "app")
      assert_eq(c.password, Some("s3cret"))
      assert_eq(c.host, "override")
      assert_eq(c.port, 6543)
      assert_eq(c.database, "main")
      assert_eq(c.ssl_mode, Require)
      assert_eq(c.max_connections, 4)
      assert_eq(c.acquire_timeout_ms, Some(250))
    }
    Err(e) => fail("load: \{e.pretty()}")
  }
  let bad = @SqlPg.PgConfig::config(ssl_mode=@Config.Config::string("BAD_SSL"))
  assert_true(bad.load(provider) is Err(_))
  let missing = @SqlPg.PgConfig::config(url=@Config.Config::redacted("NOPE"))
  assert_true(missing.load(provider) is Err(_))
}

///|
async test "PgClient::layer_config fails with a config error before connecting" {
  let connected : Ref[Bool] = { val: false, }
  let transport : @SqlPg.PgTransport = _ => {
    connected.val = true
    Failure(@Sql.SqlError::connection("unreachable"))
  }
  let layer = @SqlPg.PgClient::layer_config(
    @SqlPg.PgConfig::config(url=@Config.Config::redacted("DATABASE_URL")),
    config_provider=@Config.ConfigProvider::from_map({
      "DATABASE_URL": "mysql://nope",
    }),
    transport~,
  )
  let scope = @Async.AsyncScope::new()
  match layer.build_scoped(scope) {
    ExitFailure(cause) =>
      match cause.find_error_option() {
        Some(e) => {
          inspect(e.reason().tag(), content="ConnectionError")
          assert_eq(e.reason().info().operation, Some("config"))
        }
        None => fail("expected a typed failure")
      }
    ExitSuccess(_) => fail("expected the layer to fail")
  }
  ignore(scope.close_sequential(Succeeded, 1000))
  assert_false(connected.val)
}
