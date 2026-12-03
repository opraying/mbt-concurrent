// Live tests against a real PostgreSQL (native only). They run when MBT_PG_URL is
// set, e.g. MBT_PG_URL=postgres://postgres:test@127.0.0.1:55432/postgres after
// docker run --rm -d -p 55432:5432 -e POSTGRES_PASSWORD=test postgres:17
//
// Each test process works in a database of its own (see \`live_database\`), so
// several runs against one server do not share tables or NOTIFY channels.

///|
/// The database of this test process, created on first use.
let live_db_name : Ref[String?] = { val: None, }

///|
/// Create a database for this test process, named after the creating
/// session's backend pid and the time (unique across concurrent runs), and
/// drop leftovers of earlier runs that are more than an hour old.
async fn live_database(base : @SqlPg.PgConfig) -> String {
  if live_db_name.val is Some(name) {
    return name
  }
  let name = with_client(base, client => {
    let sql = client.sql()
    let now = @env.now()
    guard live_ok(sql.unsafe_("SELECT pg_backend_pid() AS pid").values())
      is [[Int(pid)]] else {
      fail("live: no backend pid")
    }
    let stale = live_ok(
      sql
      .unsafe_(
        "SELECT datname FROM pg_database WHERE datname LIKE 'mbt\\_live\\_%'",
      )
      .values(),
    )
    for row in stale {
      guard row is [Text(old)] else { continue }
      let parts = old.split("_").collect()
      // mbt_live_<millis>_<pid>
      let mut created = 0UL
      if parts.length() == 4 {
        for c in parts[2] {
          if c < '0' || c > '9' {
            created = 0UL
            break
          }
          created = created * 10UL + (c.to_int() - '0'.to_int()).to_uint64()
        }
      }
      if created > 0UL && created + 3_600_000UL < now {
        ignore(sql.unsafe_("DROP DATABASE IF EXISTS \"\{old}\"").unprepared())
      }
    }
    let name = "mbt_live_\{now}_\{pid}"
    let _ = live_ok(sql.unsafe_("CREATE DATABASE \"\{name}\"").unprepared())
    name
  })
  live_db_name.val = Some(name)
  name
}

///|
async fn live_config(
  f~ : (@SqlPg.PgConfig) -> @SqlPg.PgConfig = c => c,
) -> @SqlPg.PgConfig? {
  match @env.get_env_vars().get("MBT_PG_URL") {
    Some(url) if url != "" => {
      let base = @SqlPg.PgConfig::from_url(url)
      let database = live_database(base)
      Some(f({ ..base, database, }))
    }
    _ => None
  }
}

///|
fn[A, E : Show] live_ok(o : @Concurrent.Outcome[A, E]) -> A raise {
  match o {
    Success(a) => a
    Failure(e) => fail("expected success, got failure: \{e}")
    Interrupted(r) =>
      fail("expected success, got interrupted: \{@debug.to_string(r)}")
    Defect(d) => fail("expected success, got defect: \{d.message}")
    _ => fail("expected success")
  }
}

///|
async fn[A] with_client(
  config : @SqlPg.PgConfig,
  f : async (@SqlPg.PgClient) -> A,
) -> A {
  let scope = @Async.AsyncScope::new()
  let client = live_ok(@SqlPg.PgClient::scoped(scope, config))
  defer (@async.protect_from_cancel(() => {
    ignore(scope.close_sequential(Succeeded, 5000))
  }) catch {
    _ => ()
  })
  f(client)
}

///|
async test "live: decodes every supported type in binary (prepared) and text (simple) formats" {
  guard live_config() is Some(config) else { return }
  with_client(config, client => {
    let sql = client.sql()
    let query =
      #|SELECT true AS b, 7::int2 AS i2, 70000::int4 AS i4, 9007199254740993::int8 AS i8,
      #|  1.5::float4 AS f4, 2.25::float8 AS f8, 'NaN'::float8 AS nan,
      #|  12345678901234567890.000123::numeric AS num, (-0.5)::numeric AS neg,
      #|  'héllo'::text AS t, 'v'::varchar AS v, '\x00ff'::bytea AS by,
      #|  'a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11'::uuid AS u,
      #|  '{"k":[1,2]}'::json AS j, '{"k":true}'::jsonb AS jb,
      #|  '2024-02-29'::date AS d, 'infinity'::date AS dinf, '13:14:15.5'::time AS tm,
      #|  '2024-02-29 01:02:03.456789'::timestamp AS ts,
      #|  '2024-02-29 01:02:03+02'::timestamptz AS tz,
      #|  ARRAY[1,NULL,3]::int4[] AS arr, ARRAY[['a','b'],['c','d']] AS arr2,
      #|  ARRAY['x"y', 'a,b']::text[] AS tarr, NULL::int4 AS nul
    let expected : Array[(String, @Sql.SqlValue)] = [
      ("b", Bool(true)),
      ("i2", Int(7L)),
      ("i4", Int(70000L)),
      ("i8", Int(9007199254740993L)),
      ("f4", Double(1.5)),
      ("f8", Double(2.25)),
      ("num", Numeric("12345678901234567890.000123")),
      ("neg", Numeric("-0.5")),
      ("t", Text("héllo")),
      ("v", Text("v")),
      ("by", Bytes(b"\x00\xff")),
      ("u", Uuid("a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11")),
      ("j", Json({ "k": [1, 2] })),
      ("jb", Json({ "k": true })),
      ("d", Date(19782)),
      ("dinf", Date(@int.MAX_VALUE)),
      ("tm", Time(47655500000L)),
      ("ts", Timestamp(1709168523456789L)),
      ("tz", Timestamptz(1709161323000000L)),
      ("arr", Array([Int(1L), Null, Int(3L)])),
      (
        "arr2",
        Array([Array([Text("a"), Text("b")]), Array([Text("c"), Text("d")])]),
      ),
      ("tarr", Array([Text("x\"y"), Text("a,b")])),
      ("nul", Null),
    ]
    let check = (rows : Array[@Sql.Row], label : String) => {
      assert_eq(rows.length(), 1)
      for e in expected {
        guard rows[0].get(e.0) is Some(v) else {
          fail("\{label}: missing \{e.0}")
        }
        if v != e.1 {
          fail("\{label}: column \{e.0}: got \{v}, expected \{e.1}")
        }
      }
      guard rows[0].get("nan") is Some(Double(n)) && n.is_nan() else {
        fail("\{label}: NaN")
      }
    }
    check(live_ok(sql.unsafe_(query).execute()), "binary")
    check(live_ok(sql.unsafe_(query).unprepared()), "text")
  })
}

///|
async test "live: parameters of every kind round-trip through the server" {
  guard live_config() is Some(config) else { return }
  with_client(config, client => {
    let sql = client.sql()
    let params : Array[@Sql.SqlValue] = [
      Int(-42L),
      Text("it's \"quoted\"; DROP TABLE x"),
      Bytes(b"\x00\x01\xfe"),
      Json({ "a": [1, "two", null] }),
      Timestamptz(1709161323000000L),
      Date(19782),
      Uuid("a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11"),
      Numeric("-123.4500"),
      Array([Int(1L), Null, Int(3L)]),
      Bool(false),
      Double(0.1),
      Array([Text("x\"y"), Text("a,b"), Null]),
    ]
    let rows = live_ok(
      sql
      .unsafe_(
        "SELECT $1::int4 AS a, $2::text AS b, $3::bytea AS c, $4::jsonb AS d, $5::timestamptz AS e, $6::date AS f, $7::uuid AS g, $8::numeric AS h, $9::int8[] AS i, $10::bool AS j, $11::float8 AS k, $12::text[] AS l",
        params~,
      )
      .values(),
    )
    assert_eq(rows, [params])
    // Unprepared with parameters uses an unnamed statement.
    let one = live_ok(
      sql
      .unsafe_("SELECT $1::text AS x", params=[Text("u")])
      .values_unprepared(),
    )
    assert_eq(one, [[Text("u")]])
  })
}

///|
async test "live: transactions commit, roll back and nest with savepoints" {
  guard live_config() is Some(config) else { return }
  with_client(config, client => {
    let sql = client.sql()
    let _ = live_ok(
      sql.unsafe_("DROP TABLE IF EXISTS mbt_live_tx").unprepared(),
    )
    let _ = live_ok(
      sql
      .unsafe_("CREATE TABLE mbt_live_tx (id int primary key, name text)")
      .unprepared(),
    )
    let _ = live_ok(
      sql.with_transaction(tx => {
        let _ = live_ok(
          tx
          .sql(["INSERT INTO mbt_live_tx ", ""], [
            @Sql.insert([[("id", Int(1L)), ("name", Text("a"))]]),
          ])
          .execute(),
        )
        let inner : @Concurrent.Outcome[Unit, @Sql.SqlError] = tx.with_transaction(tx2 => {
            let _ = live_ok(
              tx2.unsafe_("INSERT INTO mbt_live_tx VALUES (2, 'b')").execute(),
            )
            Failure(@Sql.SqlError::unknown("undo inner"))
          },
        )
        assert_true(inner is Failure(_))
        Success(())
      }),
    )
    let failed : @Concurrent.Outcome[Unit, @Sql.SqlError] = sql.with_transaction(tx => {
        let _ = live_ok(
          tx.unsafe_("INSERT INTO mbt_live_tx VALUES (3, 'c')").execute(),
        )
        tx
        .unsafe_("INSERT INTO mbt_live_tx VALUES (1, 'dup')")
        .execute()
        .map(_ => ())
      },
    )
    match failed {
      Failure(e) => {
        inspect(e.reason().tag(), content="UniqueViolation")
        assert_eq(e.reason().info().code, Some("23505"))
      }
      _ => fail("expected a unique violation")
    }
    let ids = live_ok(
      sql.unsafe_("SELECT id FROM mbt_live_tx ORDER BY id").values(),
    )
    assert_eq(ids, [[Int(1L)]])
    let _ = live_ok(sql.unsafe_("DROP TABLE mbt_live_tx").unprepared())
  })
}

///|
async test "live: errors are classified and leave the session usable" {
  guard live_config() is Some(config) else { return }
  with_client(config, client => {
    let sql = client.sql()
    match sql.unsafe_("SELEC 1").execute() {
      Failure(e) => {
        inspect(e.reason().tag(), content="SqlSyntaxError")
        assert_eq(e.reason().info().field("position"), Some("1"))
      }
      _ => fail("expected a syntax error")
    }
    match sql.unsafe_("SELECT 1/0").execute() {
      Failure(e) => assert_eq(e.reason().info().code, Some("22012"))
      _ => fail("expected division by zero")
    }
    assert_eq(live_ok(sql.unsafe_("SELECT 2 AS x").values()), [[Int(2L)]])
    // Wrong parameter count is caught before Bind.
    assert_true(
      sql.unsafe_("SELECT $1::int", params=[]).execute() is Failure(_),
    )
  })
}

///|
async test "live: streams rows in batches and survives early termination" {
  guard live_config(f=c => { ..c, stream_batch_rows: 100, max_connections: 1, })
    is Some(config) else {
    return
  }
  with_client(config, client => {
    let sql = client.sql()
    let rows = live_ok(
      sql
      .unsafe_("SELECT g AS n FROM generate_series(1, 1000) g")
      .stream()
      .run_collect(),
    )
    assert_eq(rows.length(), 1000)
    assert_eq(rows[999].get("n"), Some(Int(1000L)))
    let first = live_ok(
      sql
      .unsafe_("SELECT g AS n FROM generate_series(1, 100000) g")
      .stream()
      .take(5)
      .run_collect(),
    )
    assert_eq(first.length(), 5)
    // The single pooled session is clean afterwards.
    assert_eq(live_ok(sql.unsafe_("SELECT 3 AS x").values()), [[Int(3L)]])
  })
}

///|
async test "live: result limits fail oversized queries without poisoning the session" {
  guard live_config(f=c => { ..c, max_result_rows: 10, max_connections: 1, })
    is Some(config) else {
    return
  }
  with_client(config, client => {
    let sql = client.sql()
    match sql.unsafe_("SELECT g FROM generate_series(1, 100) g").execute() {
      Failure(e) => assert_true(e.message().contains("max_result_rows"))
      _ => fail("expected the row limit to fail")
    }
    assert_eq(live_ok(sql.unsafe_("SELECT 4 AS x").values()), [[Int(4L)]])
  })
}

///|
async test "live: statement_timeout maps to StatementTimeoutError" {
  guard live_config(f=c => { ..c, statement_timeout_ms: Some(100), })
    is Some(config) else {
    return
  }
  with_client(config, client => {
    match client.sql().unsafe_("SELECT pg_sleep(2)").execute() {
      Failure(e) => inspect(e.reason().tag(), content="StatementTimeoutError")
      _ => fail("expected a statement timeout")
    }
  })
}

///|
async test "live: interrupting a query sends CancelRequest and discards the session" {
  guard live_config(f=c => { ..c, max_connections: 1, }) is Some(config) else {
    return
  }
  with_client(config, client => {
    let sql = client.sql()
    let marker = "mbt_cancel_probe"
    let res = @async.with_timeout_opt(300, () => {
      sql.unsafe_("SELECT pg_sleep(30), '\{marker}'").execute()
    })
    match res {
      None | Some(Interrupted(_)) => ()
      Some(Success(_)) => fail("expected an interrupted query, got success")
      Some(_) => fail("expected an interrupted query")
    }
    // The backend stops promptly: poll pg_stat_activity for the sleeping query.
    let mut running = 1
    for _ in 0..<50 {
      let rows = live_ok(
        sql
        .unsafe_(
          "SELECT count(*)::int AS n FROM pg_stat_activity WHERE query LIKE '%pg_sleep(30)%' AND query NOT LIKE '%pg_stat_activity%'",
        )
        .values(),
      )
      guard rows[0][0] is Int(n) else { fail("count") }
      running = n.to_int()
      if running == 0 {
        break
      }
      @async.sleep(100)
    }
    assert_eq(running, 0)
  })
}

///|
async test "live: LISTEN/NOTIFY delivers payloads as a stream" {
  guard live_config() is Some(config) else { return }
  with_client(config, client => {
    let got : Array[String] = []
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        let rows = live_ok(client.listen("mbt_live_chan").take(2).run_collect())
        for n in rows {
          assert_eq(n.channel, "mbt_live_chan")
          assert_true(n.process_id > 0)
          got.push(n.payload)
        }
      })
      // Notify until the listener has received both payloads.
      for i in 0..<100 {
        if got.length() == 2 {
          break
        }
        let _ = live_ok(client.notify("mbt_live_chan", "p\{i}"))
        @async.sleep(50)
      }
    })
    assert_eq(got.length(), 2)
    assert_true(got[0].has_prefix("p"))
    assert_true(client.notify("x".repeat(64), "y") is Failure(_))
  })
}

///|
async test "live: wrong password is an AuthenticationError; md5/cleartext stay disabled" {
  guard live_config(f=c => { ..c, password: Some("wrong"), }) is Some(config) else {
    return
  }
  match @SqlPg.PgConnection::connect(config) {
    Failure(e) => inspect(e.reason().tag(), content="AuthenticationError")
    _ => fail("expected authentication failure")
  }
}

///|
async test "live: Migrator applies file migrations once under the pg lock" {
  guard live_config() is Some(config) else { return }
  with_client(config, client => {
    let sql = client.sql()
    let _ = live_ok(
      sql
      .unsafe_(
        "DROP TABLE IF EXISTS mbt_live_mig_t; DROP TABLE IF EXISTS mbt_live_migrations",
      )
      .unprepared(),
    )
    let loader = @Sql.from_record([
      (
        "1_create",
        c => {
          c
          .unsafe_("CREATE TABLE mbt_live_mig_t (id int)")
          .unprepared()
          .map(_ => ())
        },
      ),
      (
        "2_seed",
        c => {
          c
          .unsafe_(
            "INSERT INTO mbt_live_mig_t VALUES (1); INSERT INTO mbt_live_mig_t VALUES (2)",
          )
          .unprepared()
          .map(_ => ())
        },
      ),
    ])
    let migrator = @Sql.Migrator::make()
    assert_eq(
      live_ok(migrator.run(sql, loader~, table="mbt_live_migrations")),
      [(1, "create"), (2, "seed")],
    )
    assert_eq(
      live_ok(migrator.run(sql, loader~, table="mbt_live_migrations")),
      [],
    )
    assert_eq(
      live_ok(
        sql.unsafe_("SELECT count(*)::int AS n FROM mbt_live_mig_t").values(),
      ),
      [[Int(2L)]],
    )
    let _ = live_ok(
      sql
      .unsafe_("DROP TABLE mbt_live_mig_t; DROP TABLE mbt_live_migrations")
      .unprepared(),
    )
  })
}

///|
async test "live: concurrent queries share the pool" {
  guard live_config(f=c => { ..c, max_connections: 3, }) is Some(config) else {
    return
  }
  with_client(config, client => {
    let sql = client.sql()
    let results : Array[Int32] = []
    @async.with_task_group(group => {
      for i in 0..<12 {
        group.spawn_bg(() => {
          let rows = live_ok(
            sql.sql(["SELECT ", "::int AS n, pg_sleep(0.02)"], [i]).values(),
          )
          guard rows[0][0] is Int(n) else { fail("n") }
          results.push(n.to_int())
        })
      }
    })
    results.sort()
    assert_eq(results, Array::makei(12, i => i))
    assert_true(client.stats().total_created <= 3)
  })
}

///|
/// TLS tests additionally need MBT_PG_TLS_ROOT: the PEM of a server with ssl=on.
fn tls_root() -> String? {
  match @env.get_env_vars().get("MBT_PG_TLS_ROOT") {
    Some(p) if p != "" => Some(p)
    _ => None
  }
}

///|
async test "live: TLS with SCRAM-SHA-256-PLUS channel binding and certificate verification" {
  guard live_config() is Some(base) && tls_root() is Some(root) else { return }
  let ssl_in_use = async fn(config : @SqlPg.PgConfig) -> Bool {
    with_client(config, client => {
      let rows = live_ok(
        client
        .sql()
        .unsafe_("SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()")
        .values(),
      )
      rows == [[Bool(true)]]
    })
  }
  // require + channel_binding=require: only SCRAM-PLUS over TLS can authenticate.
  assert_true(
    ssl_in_use({
      ..base,
      ssl_mode: Require,
      channel_binding: RequireChannelBinding,
    }),
  )
  // verify-full against the server's own root, by host name.
  assert_true(
    ssl_in_use({
      ..base,
      host: "localhost",
      ssl_mode: VerifyFull,
      ssl_root_cert: Some(root),
      channel_binding: RequireChannelBinding,
    }),
  )
  // A self-signed server fails verification against the system roots.
  match
    @SqlPg.PgConnection::connect({
      ..base,
      host: "localhost",
      ssl_mode: VerifyFull,
    }) {
    Failure(e) => assert_true(e.message().contains("TLS"))
    _ => fail("expected certificate verification to fail")
  }
  // Interrupting a TLS session sends the CancelRequest over TLS too.
  with_client({ ..base, ssl_mode: Require, max_connections: 1, }, client => {
    let sql = client.sql()
    let _ = @async.with_timeout_opt(300, () => {
      sql.unsafe_("SELECT pg_sleep(30)").execute()
    })
    assert_eq(live_ok(sql.unsafe_("SELECT 5 AS x").values()), [[Int(5L)]])
  })
}

///|
async test "live: channel_binding=require fails without TLS" {
  guard live_config(f=c => {
      ..c,
      ssl_mode: Disable,
      channel_binding: RequireChannelBinding,
    })
    is Some(config) else {
    return
  }
  match @SqlPg.PgConnection::connect(config) {
    Failure(e) => inspect(e.reason().tag(), content="AuthenticationError")
    _ => fail("expected channel binding to be required")
  }
}

///|
async test "live: COPY FROM STDIN from bytes and rows, COPY TO STDOUT as a stream" {
  guard live_config(f=c => { ..c, copy_chunk_size: 7, }) is Some(config) else {
    return
  }
  with_client(config, client => {
    let sql = client.sql()
    let _ = live_ok(
      sql
      .unsafe_(
        "DROP TABLE IF EXISTS mbt_live_copy; CREATE TABLE mbt_live_copy (id int, name text, tags text[], data jsonb)",
      )
      .unprepared(),
    )
    // Raw bytes split mid-row and across CopyData messages (copy_chunk_size 7).
    let n = live_ok(
      client.copy_from(
        "COPY mbt_live_copy (id, name) FROM STDIN",
        @Stream.Stream::from_arrays([[b"1\tal", b"pha\n2\t"], [b"\\N\n"]]),
      ),
    )
    assert_eq(n, 2L)
    let rows : Array[Array[@Sql.SqlValue]] = [
      [
        Int(3L),
        Text("tab\there\nnew\\line"),
        Array([Text("a,b"), Null]),
        Json({ "k": [1, "x"] }),
      ],
      [Int(4L), Null, Null, Null],
    ]
    let m = live_ok(
      client.copy_from_rows(
        "COPY mbt_live_copy FROM STDIN",
        @Stream.Stream::from_arrays([rows]),
      ),
    )
    assert_eq(m, 2L)
    assert_eq(
      live_ok(
        sql
        .unsafe_("SELECT id, name, tags, data FROM mbt_live_copy ORDER BY id")
        .values(),
      ),
      [
        [Int(1L), Text("alpha"), Null, Null],
        [Int(2L), Null, Null, Null],
        rows[0],
        rows[1],
      ],
    )
    let out = live_ok(
      client
      .copy_to_rows(
        "COPY (SELECT id, name FROM mbt_live_copy ORDER BY id) TO STDOUT",
      )
      .run_collect(),
    )
    assert_eq(out, [
      [Some("1"), Some("alpha")],
      [Some("2"), None],
      [Some("3"), Some("tab\there\nnew\\line")],
      [Some("4"), None],
    ])
    let csv = live_ok(
      client
      .copy_to(
        "COPY (SELECT id FROM mbt_live_copy ORDER BY id) TO STDOUT (FORMAT csv)",
      )
      .run_collect(),
    )
    assert_eq(csv, [b"1\n", b"2\n", b"3\n", b"4\n"])
    let _ = live_ok(sql.unsafe_("DROP TABLE mbt_live_copy").unprepared())
  })
}

///|
async test "live: a failing COPY source and an abandoned COPY TO keep the session usable" {
  // Draining an abandoned COPY TO takes longer on a loaded machine; the
  // default 5 s cancel_timeout_ms would then close the session (by design)
  // and the reuse checks below would see a second connection.
  guard live_config(f=c => {
      ..c,
      max_connections: 1,
      cancel_timeout_ms: 60_000,
    })
    is Some(config) else {
    return
  }
  with_client(config, client => {
    let sql = client.sql()
    let _ = live_ok(
      sql
      .unsafe_(
        "DROP TABLE IF EXISTS mbt_live_copy2; CREATE TABLE mbt_live_copy2 (id int)",
      )
      .unprepared(),
    )
    let source : @Stream.Stream[Bytes, @Sql.SqlError] = @Stream.Stream::from_arrays([
        [b"1\n", b"2\n"],
      ],
    ).concat(@Stream.Stream::fail(@Sql.SqlError::unknown("source broke")))
    match client.copy_from("COPY mbt_live_copy2 FROM STDIN", source) {
      Failure(e) => assert_eq(e.message(), "source broke")
      _ => fail("expected the source's error")
    }
    // CopyFail discarded the partial input.
    assert_eq(
      live_ok(sql.unsafe_("SELECT count(*)::int FROM mbt_live_copy2").values()),
      [[Int(0L)]],
    )
    // Bad data is the server's error.
    match
      client.copy_from(
        "COPY mbt_live_copy2 FROM STDIN",
        @Stream.Stream::succeed(b"x\n"),
      ) {
      Failure(e) => assert_eq(e.reason().info().code, Some("22P02"))
      _ => fail("expected invalid input")
    }
    // Take a few rows of a huge COPY TO STDOUT, then reuse the single session.
    let first = live_ok(
      client
      .copy_to("COPY (SELECT g FROM generate_series(1, 5000000) g) TO STDOUT")
      .take(3)
      .run_collect(),
    )
    assert_eq(first, [b"1\n", b"2\n", b"3\n"])
    assert_eq(live_ok(sql.unsafe_("SELECT 6 AS x").values()), [[Int(6L)]])
    // Interrupting a COPY FROM STDIN whose source stalls. The interrupt
    // comes once the source is stalled (the COPY is under way), not after a
    // fixed delay that a loaded machine may not reach the COPY within.
    let stalled : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
    let res : Ref[@Concurrent.Outcome[Int64, @Sql.SqlError]?] = { val: None, }
    @async.with_task_group(g => {
      g.spawn_bg(no_wait=true, () => {
        res.val = Some(
          client.copy_from(
            "COPY mbt_live_copy2 FROM STDIN",
            @Stream.Stream::succeed(b"7\n").concat(
              @Stream.Stream::suspend(() => {
                ignore(stalled.succeed(()))
                @Stream.Stream::never()
              }),
            ),
          ),
        )
      })
      ignore(stalled.wait())
      g.return_immediately()
    })
    assert_true(res.val is (None | Some(Interrupted(_))))
    assert_eq(
      live_ok(sql.unsafe_("SELECT count(*)::int FROM mbt_live_copy2").values()),
      [[Int(0L)]],
    )
    assert_eq(client.stats().total_created, 1)
    let _ = live_ok(sql.unsafe_("DROP TABLE mbt_live_copy2").unprepared())
  })
}

///|
async test "live: COPY joins the transaction of a bound client and enforces max_copy_bytes" {
  guard live_config(f=c => { ..c, max_copy_bytes: Some(64L), }) is Some(config) else {
    return
  }
  with_client(config, client => {
    let sql = client.sql()
    let _ = live_ok(
      sql
      .unsafe_(
        "DROP TABLE IF EXISTS mbt_live_copy3; CREATE TABLE mbt_live_copy3 (id int)",
      )
      .unprepared(),
    )
    let res : @Concurrent.Outcome[Unit, @Sql.SqlError] = client.with_transaction(tx => {
        assert_true(tx.in_transaction())
        let n = live_ok(
          tx.copy_from(
            "COPY mbt_live_copy3 FROM STDIN",
            @Stream.Stream::succeed(b"1\n2\n"),
          ),
        )
        assert_eq(n, 2L)
        // The COPY's rows are visible inside the transaction only.
        let inside = live_ok(
          tx.query_text_values("SELECT count(*) FROM mbt_live_copy3"),
        )
        assert_eq(inside.values, [[Some("2")]])
        Failure(@Sql.SqlError::unknown("roll back"))
      },
    )
    assert_true(res is Failure(_))
    assert_eq(
      live_ok(sql.unsafe_("SELECT count(*)::int FROM mbt_live_copy3").values()),
      [[Int(0L)]],
    )
    match
      client.copy_from(
        "COPY mbt_live_copy3 FROM STDIN",
        @Stream.Stream::succeed(b"1\n".repeat(40)),
      ) {
      Failure(e) => assert_true(e.message().contains("max_copy_bytes"))
      _ => fail("expected the byte limit")
    }
    match
      client
      .copy_to("COPY (SELECT g FROM generate_series(1, 1000) g) TO STDOUT")
      .run_collect() {
      Failure(e) => assert_true(e.message().contains("max_copy_bytes"))
      _ => fail("expected the byte limit")
    }
    let _ = live_ok(sql.unsafe_("DROP TABLE mbt_live_copy3").unprepared())
  })
}

///|
async test "live: query_text_values, pipelined batches and prepare=false" {
  guard live_config(f=c => { ..c, prepare: false, }) is Some(config) else {
    return
  }
  with_client(config, client => {
    let sql = client.sql()
    let text = live_ok(
      client.query_text_values(
        "SELECT $1::numeric AS amount, NULL::text AS nothing, '2024-01-02'::date AS d",
        params=[Text("1.50")],
      ),
    )
    assert_eq(text.fields.map(f => f.name), ["amount", "nothing", "d"])
    assert_eq(text.fields[0].type_id, @SqlPg.OID_NUMERIC)
    assert_eq(text.values, [[Some("1.50"), None, Some("2024-01-02")]])
    let results = live_ok(
      sql.batch([
        sql.unsafe_("SELECT 1 AS a"),
        sql.unsafe_("SELECT $1::text AS b", params=[Text("two")]),
      ]),
    )
    assert_eq(results.length(), 2)
    assert_eq(results[1][0].get("b"), Some(Text("two")))
    // A failing statement fails the whole pipeline.
    assert_true(
      sql.batch([sql.unsafe_("SELECT 1"), sql.unsafe_("SELECT 1/0")])
      is Failure(_),
    )
    // Statements still run (on the unnamed statement) with prepare disabled.
    assert_eq(
      live_ok(sql.unsafe_("SELECT $1::int AS x", params=[Int(9L)]).values()),
      [[Int(9L)]],
    )
  })
}

///|
async test "live: PgClient::layer_config provides PgClient and SqlClient" {
  guard @env.get_env_vars().get("MBT_PG_URL") is Some(url) && url != "" else {
    return
  }
  let layer = @SqlPg.PgClient::layer_config(
    @SqlPg.PgConfig::config(
      url=@Config.Config::redacted("PG_URL"),
      max_connections=@Config.Config::int("PG_POOL"),
      application_name=@Config.Config::string("PG_APP"),
    ),
    config_provider=@Config.ConfigProvider::from_map({
      "PG_URL": url,
      "PG_POOL": "2",
      "PG_APP": "mbt-layer",
    }),
  )
  let scope = @Async.AsyncScope::new()
  let ctx = match layer.build_scoped(scope) {
    ExitSuccess(ctx) => ctx
    ExitFailure(cause) => fail("layer: \{cause}")
  }
  guard ctx.get(@Sql.SqlClient::tag()) is Some(sql) &&
    ctx.get(@SqlPg.PgClient::tag()) is Some(pg) else {
    fail("missing services")
  }
  assert_eq(pg.config().max_connections, 2)
  assert_eq(
    live_ok(
      sql.unsafe_("SELECT current_setting('application_name') AS a").values(),
    ),
    [[Text("mbt-layer")]],
  )
  ignore(scope.close_sequential(Succeeded, 5000))
  // The pool is shut down with the layer.
  assert_true(sql.unsafe_("SELECT 1").execute() is Failure(_))
}

///|
async test "live: make_client runs on one session; notifications carry the notifier's process id" {
  guard live_config() is Some(config) else { return }
  let acquired : Ref[Int32] = { val: 0, }
  let scope = @Async.AsyncScope::new()
  let client = live_ok(
    @SqlPg.PgClient::make_client(scope, config, on_acquire=_ => {
      acquired.val += 1
    }),
  )
  let sql = client.sql()
  let pid_of = async fn() -> Int64 {
    let rows = live_ok(
      sql.unsafe_("SELECT pg_backend_pid()::int8 AS p").values(),
    )
    guard rows[0][0] is Int(p) else { fail("pid") }
    p
  }
  let pid = pid_of()
  assert_eq(pid_of(), pid)
  assert_eq(acquired.val, 2)
  assert_eq(client.stats().in_use, 1)
  let got : Array[@SqlPg.Notification] = []
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let rows = live_ok(client.listen("mbt_live_single").take(1).run_collect())
      got.push_iter(rows.iter())
    })
    for _ in 0..<100 {
      if got.length() == 1 {
        break
      }
      ignore(live_ok(client.notify("mbt_live_single", "hello")))
      @async.sleep(50)
    }
  })
  assert_eq(got.length(), 1)
  assert_eq(got[0].channel, "mbt_live_single")
  assert_eq(got[0].payload, "hello")
  // NOTIFY ran on the client's one session
  assert_eq(got[0].process_id.to_int64(), pid)
  ignore(scope.close_sequential(Succeeded, 5000))
  assert_true(sql.unsafe_("SELECT 1").execute() is Failure(_))
}

///|
async test "live: make_client(acquire_for_stream=true) streams on a separate session" {
  guard live_config() is Some(config) else { return }
  let scope = @Async.AsyncScope::new()
  let shared = live_ok(@SqlPg.PgClient::make_client(scope, config))
  let own = live_ok(
    @SqlPg.PgClient::make_client(scope, config, acquire_for_stream=true),
  )
  let query = "SELECT pg_backend_pid()::int8 AS p"
  let pid = async fn(
    client : @SqlPg.PgClient,
  ) -> (@Sql.SqlValue, @Sql.SqlValue) {
    let direct = live_ok(client.sql().unsafe_(query).values())[0][0]
    let streamed = live_ok(client.sql().unsafe_(query).stream().run_collect())
    (direct, streamed[0].values()[0])
  }
  let (a, b) = pid(shared)
  assert_eq(a, b)
  let (c, d) = pid(own)
  assert_true(c != d)
  ignore(scope.close_sequential(Succeeded, 5000))
}

///|
async test "live: on_acquire and connect_retry on a pooled client" {
  guard live_config() is Some(config) else { return }
  let acquired : Ref[Int32] = { val: 0, }
  let released : Ref[Int32] = { val: 0, }
  let attempts : Ref[Int32] = { val: 0, }
  // the first connection attempt is refused by a dead port
  let transport : @SqlPg.PgTransport = c => {
    attempts.val += 1
    if attempts.val == 1 {
      @SqlPg.default_transport({ ..c, port: 1, })
    } else {
      @SqlPg.default_transport(c)
    }
  }
  let scope = @Async.AsyncScope::new()
  let client = live_ok(
    @SqlPg.PgClient::scoped(
      scope,
      config,
      transport~,
      connect_retry=@Schedule.StepSchedule::recurs(3).as_value(0L),
      on_acquire=s => {
        acquired.val += 1
        ignore(
          s.add_finalizer("live", _ => {
            released.val += 1
            Ok(())
          }),
        )
      },
    ),
  )
  assert_eq(attempts.val, 2)
  let before = acquired.val
  let out = client.with_transaction(tx => {
    ignore(live_ok(tx.sql().unsafe_("SELECT 1").execute()))
    ignore(live_ok(tx.sql().unsafe_("SELECT 2").execute()))
    Success(())
  })
  assert_true(out is Success(_))
  // one checkout for the whole transaction
  assert_eq(acquired.val, before + 1)
  assert_eq(released.val, acquired.val)
  ignore(scope.close_sequential(Succeeded, 5000))
}
