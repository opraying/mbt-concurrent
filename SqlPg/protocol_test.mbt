///|
test "frontend messages have the documented layout" {
  assert_eq(@SqlPg.encode_ssl_request(), b"\x00\x00\x00\x08\x04\xd2\x16\x2f")
  assert_eq(@SqlPg.encode_sync(), b"S\x00\x00\x00\x04")
  assert_eq(@SqlPg.encode_flush(), b"H\x00\x00\x00\x04")
  assert_eq(@SqlPg.encode_terminate(), b"X\x00\x00\x00\x04")
  assert_eq(@SqlPg.encode_query("SELECT 1"), b"Q\x00\x00\x00\x0dSELECT 1\x00")
  assert_eq(
    @SqlPg.encode_cancel_request(1, b"\x00\x00\x00\x02"),
    b"\x00\x00\x00\x10\x04\xd2\x16\x2e\x00\x00\x00\x01\x00\x00\x00\x02",
  )
  assert_eq(
    @SqlPg.encode_bind("", "s1", [Some(b"42"), None], [1]),
    b"B\x00\x00\x00\x1a\x00s1\x00\x00\x00\x00\x02\x00\x00\x00\x0242\xff\xff\xff\xff\x00\x01\x00\x01",
  )
  assert_eq(
    @SqlPg.encode_execute("", 10),
    b"E\x00\x00\x00\x09\x00\x00\x00\x00\x0a",
  )
  // NUL bytes cannot be smuggled into identifiers or SQL text.
  assert_true(raises(() => ignore(@SqlPg.encode_query("SELECT 1\u{0}; DROP"))))
}

///|
test "MessageReader frames messages split across arbitrary chunks" {
  let stream = b"Z\x00\x00\x00\x05IC\x00\x00\x00\x0dSELECT 1\x00D\x00\x00\x00\x0f\x00\x02\x00\x00\x00\x011\xff\xff\xff\xff"
  for split in 1..<stream.length() {
    let r = @SqlPg.MessageReader::new()
    let out : Array[@SqlPg.BackendMessage] = []
    r.feed(stream[:split])
    while r.next() is Some(m) {
      out.push(m)
    }
    r.feed(stream[split:])
    while r.next() is Some(m) {
      out.push(m)
    }
    assert_eq(out, [
      ReadyForQuery(status=b'I'),
      CommandComplete(tag="SELECT 1"),
      DataRow([Some(b"1"), None]),
    ])
    assert_eq(r.buffered(), 0)
  }
}

///|
test "backend decoding rejects malformed and oversized messages" {
  let r = @SqlPg.MessageReader::new(max_message_size=100)
  r.feed(b"D\x00\x00\x01\x00")
  assert_true(raises(() => ignore(r.next())))
  assert_true(
    raises(() => {
      ignore(@SqlPg.decode_message(b'D', b"\x00\x01\x00\x00\x00\x09ab"))
    }),
  )
  assert_true(raises(() => ignore(@SqlPg.decode_message(b'?', b""))))
  assert_true(
    raises(() => ignore(@SqlPg.decode_message(b'C', b"no terminator"))),
  )
  assert_eq(
    @SqlPg.decode_message(b'A', b"\x00\x00\x00\x07chan\x00hi\x00"),
    NotificationResponse(process_id=7, channel="chan", payload="hi"),
  )
  assert_eq(
    @SqlPg.decode_message(b'E', b"SERROR\x00C23505\x00nusers_pkey\x00\x00"),
    ErrorResponse([("S", "ERROR"), ("C", "23505"), ("n", "users_pkey")]),
  )
}

///|
test "error fields map to classified SqlErrors" {
  let e = @SqlPg.error_from_fields([
    ("S", "ERROR"),
    ("C", "23505"),
    ("M", "duplicate key"),
    ("D", "Key (id)=(1) already exists."),
    ("n", "users_pkey"),
  ])
  match e.reason() {
    UniqueViolation(info, constraint~) => {
      assert_eq(constraint, "users_pkey")
      assert_eq(info.message, Some("duplicate key"))
      assert_eq(info.cause, Some("Key (id)=(1) already exists."))
      assert_eq(info.field("detail"), Some("Key (id)=(1) already exists."))
    }
    _ => fail("expected UniqueViolation")
  }
  assert_eq(
    @SqlPg.error_from_fields([("C", "40P01")]).reason().tag(),
    "DeadlockError",
  )
  assert_eq(@SqlPg.parse_command_tag("INSERT 0 3"), ("INSERT", 3L))
  assert_eq(@SqlPg.parse_command_tag("CREATE TABLE"), ("CREATE", 0L))
}

///|
test "connection URLs parse with secure defaults and reserved parameters" {
  let c = @SqlPg.PgConfig::from_url(
    "postgres://us%40er:p%3Ass@db.example:6543/app?sslmode=verify-full&application_name=svc&search_path=s1&statement_timeout=500",
  )
  assert_eq(c.user, "us@er")
  assert_eq(c.password, Some("p:ss"))
  assert_eq(c.host, "db.example")
  assert_eq(c.port, 6543)
  assert_eq(c.database, "app")
  assert_eq(c.ssl_mode, VerifyFull)
  assert_eq(c.statement_timeout_ms, Some(500))
  assert_eq(c.startup_params, [("search_path", "s1")])
  assert_false(c.allow_cleartext_password || c.allow_md5_password)
  let v6 = @SqlPg.PgConfig::from_url("postgresql://[::1]:5433")
  assert_eq((v6.host, v6.port, v6.ssl_mode), ("::1", 5433, Prefer))
  assert_true(raises(() => ignore(@SqlPg.PgConfig::from_url("mysql://x"))))
  assert_true(
    raises(() => {
      ignore(@SqlPg.PgConfig::from_url("postgres://h/db?replication=true"))
    }),
  )
  assert_true(
    raises(() => {
      ignore(@SqlPg.PgConfig::from_url("postgres://h/db?options=-c%20x"))
    }),
  )
  assert_true(
    raises(() => ignore(@SqlPg.PgConfig::from_url("postgres://h:99999/db"))),
  )
  let params = @SqlPg.PgConfig::make(application_name="a").startup_parameters()
  assert_eq(params[2], ("client_encoding", "UTF8"))
}
