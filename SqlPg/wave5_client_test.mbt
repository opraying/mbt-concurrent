///|
/// A NotificationResponse from backend `pid`.
fn msg_notification(pid : Int32, channel : String, payload : String) -> Bytes {
  let body = @buffer.Buffer()
  body.write_int_be(pid)
  body.write_bytesview(@utf8.encode(channel))
  body.write_byte(b'\x00')
  body.write_bytesview(@utf8.encode(payload))
  body.write_byte(b'\x00')
  backend('A', body.to_bytes())
}

///|
/// A transport that fails `failures` times with `error`, then hands out `inner`'s
/// socket; `attempts` counts the calls.
fn flaky_transport(
  inner : @SqlPg.PgTransport,
  failures : Int32,
  attempts : Ref[Int32],
  error~ : @Sql.SqlError = @Sql.SqlError::connection("connection refused"),
) -> @SqlPg.PgTransport {
  config => {
    attempts.val += 1
    if attempts.val <= failures {
      Failure(error)
    } else {
      inner(config)
    }
  }
}

///|
async test "PgClient::listen yields the channel, payload and process id of each notification" {
  let acquired : Ref[Int32] = { val: 0, }
  let released : Ref[Int32] = { val: 0, }
  let got = with_fake_server(
    server => {
      server.accept()
      assert_eq(copy_body(server.expect('Q')), "LISTEN \"jobs\"\u{0}")
      server.send(msg_complete("LISTEN"))
      server.send(msg_ready('I'))
      server.send(msg_notification(41, "other", "ignored"))
      server.send(msg_notification(42, "jobs", "first"))
      server.send(msg_notification(43, "jobs", ""))
      // the stream ends after two notifications and closes its session
      assert_true(server.client_closed())
    },
    transport => {
      let client = @SqlPg.PgClient::make(fake_config(), transport~, on_acquire=scope => {
        acquired.val += 1
        ignore(
          scope.add_finalizer("test", _ => {
            released.val += 1
            Ok(())
          }),
        )
      })
      match client.listen("jobs").take(2).run_collect() {
        Success(rows) => rows
        other => fail("listen: \{other.map(_ => ())}")
      }
    },
  )
  assert_eq(got, [
    { process_id: 42, channel: "jobs", payload: "first", },
    { process_id: 43, channel: "jobs", payload: "", },
  ])
  assert_eq(acquired.val, 1)
  assert_eq(released.val, 1)
}

///|
async test "PgClient on_acquire runs once per checkout and its finalizers run when it ends" {
  let acquired : Ref[Int32] = { val: 0, }
  let released : Ref[Int32] = { val: 0, }
  with_fake_server(
    server => {
      server.accept()
      server.answer_select_one()
      // closing the pool terminates the session
      assert_eq(server.read_message().0, b'X')
    },
    transport => {
      let client = @SqlPg.PgClient::make(fake_config(), transport~, on_acquire=scope => {
        acquired.val += 1
        ignore(
          scope.add_finalizer("test", _ => {
            released.val += 1
            Ok(())
          }),
        )
      })
      assert_true(client.sql().unsafe_("SELECT 1").execute() is Success(_))
      assert_eq(acquired.val, 1)
      assert_eq(released.val, 1)
      // a reservation is one checkout, released with its scope
      let scope = @Async.AsyncScope::new()
      assert_true(client.reserve(scope) is Success(_))
      assert_eq(acquired.val, 2)
      assert_eq(released.val, 1)
      ignore(scope.close_sequential(Succeeded, 1000))
      assert_eq(released.val, 2)
      client.close()
    },
  )
}

///|
async test "PgClient connect_retry retries retryable connect failures only" {
  // two refused connections, then the server answers
  let attempts : Ref[Int32] = { val: 0, }
  with_fake_server(
    server => {
      server.accept()
      server.answer_select_one()
      // closing the pool terminates the session
      assert_eq(server.read_message().0, b'X')
    },
    transport => {
      let scope = @Async.AsyncScope::new()
      let out = @SqlPg.PgClient::scoped(
        scope,
        fake_config(),
        transport=flaky_transport(transport, 2, attempts),
        connect_retry=@Schedule.StepSchedule::recurs(5).as_value(0L),
      )
      assert_true(out is Success(_))
      ignore(scope.close_sequential(Succeeded, 1000))
    },
  )
  assert_eq(attempts.val, 3)
  // without a schedule the first failure is reported
  let never : @SqlPg.PgTransport = _ => {
    Failure(@Sql.SqlError::unknown("unreachable"))
  }
  attempts.val = 0
  let scope = @Async.AsyncScope::new()
  guard @SqlPg.PgClient::scoped(
      scope,
      fake_config(),
      transport=flaky_transport(never, 1, attempts),
    )
    is Failure(e) else {
    fail("expected a connection failure")
  }
  inspect(e.reason().tag(), content="ConnectionError")
  assert_eq(attempts.val, 1)
  // an authentication failure is not retried
  attempts.val = 0
  let auth = @Sql.SqlError::make(
    AuthenticationError(@Sql.SqlErrorInfo::make(message="password rejected")),
  )
  guard @SqlPg.PgClient::scoped(
      scope,
      fake_config(),
      transport=flaky_transport(never, 10, attempts, error=auth),
      connect_retry=@Schedule.StepSchedule::recurs(5).as_value(0L),
    )
    is Failure(e) else {
    fail("expected an authentication failure")
  }
  inspect(e.reason().tag(), content="AuthenticationError")
  assert_eq(attempts.val, 1)
  // the schedule bounds the retries
  attempts.val = 0
  guard @SqlPg.PgClient::scoped(
      scope,
      fake_config(),
      transport=flaky_transport(never, 10, attempts),
      connect_retry=@Schedule.StepSchedule::recurs(2).as_value(0L),
    )
    is Failure(_) else {
    fail("expected a connection failure")
  }
  assert_eq(attempts.val, 3)
  ignore(scope.close_sequential(Succeeded, 1000))
}

///|
async test "PgClient::make_client runs on one session and never reconnects" {
  let attempts : Ref[Int32] = { val: 0, }
  with_fake_server(
    server => {
      server.accept()
      server.answer_select_one()
      // the session breaks
    },
    transport => {
      let scope = @Async.AsyncScope::new()
      let client = match
        @SqlPg.PgClient::make_client(
          scope,
          fake_config(f=c => { ..c, max_connections: 8, min_connections: 4, }),
          transport=flaky_transport(transport, 0, attempts),
        ) {
        Success(c) => c
        other => fail("make_client: \{other.map(_ => ())}")
      }
      let stats = client.stats()
      assert_eq(
        (
          stats.idle,
          stats.in_use,
          stats.creating,
          stats.pending_waiters,
          stats.min_size,
          stats.max_size,
        ),
        (0, 1, 0, 0, 1, 1),
      )
      assert_true(client.sql().unsafe_("SELECT 1").execute() is Success(_))
      assert_eq(client.stats().in_use, 1)
      // the broken session fails its statement, and the client stays down
      assert_true(client.sql().unsafe_("SELECT 1").execute() is Failure(_))
      guard client.sql().unsafe_("SELECT 1").execute() is Failure(e) else {
        fail("expected the client to stay down")
      }
      inspect(e.reason().tag(), content="ConnectionError")
      assert_true(e.message().contains("session has closed"), msg=e.message())
      ignore(scope.close_sequential(Succeeded, 1000))
    },
  )
  assert_eq(attempts.val, 1)
}

///|
async test "PgClient::make_client fails when its session cannot be opened" {
  let never : @SqlPg.PgTransport = _ => {
    Failure(@Sql.SqlError::unknown("unreachable"))
  }
  let attempts : Ref[Int32] = { val: 0, }
  let scope = @Async.AsyncScope::new()
  guard @SqlPg.PgClient::make_client(
      scope,
      fake_config(),
      transport=flaky_transport(never, 1, attempts),
    )
    is Failure(e) else {
    fail("expected a connection failure")
  }
  inspect(e.reason().tag(), content="ConnectionError")
  assert_eq(attempts.val, 1)
  ignore(scope.close_sequential(Succeeded, 1000))
}

///|
async test "PgClient::layer_config reports a client failure as PgLayerError::Sql" {
  let transport : @SqlPg.PgTransport = _ => {
    Failure(@Sql.SqlError::connection("unreachable"))
  }
  let layer = @SqlPg.PgClient::layer_config(
    @SqlPg.PgConfig::config(url=@Config.Config::redacted("DATABASE_URL")),
    config_provider=@Config.ConfigProvider::from_map({
      "DATABASE_URL": "postgres://app@db/main",
    }),
    transport~,
  )
  let scope = @Async.AsyncScope::new()
  match layer.build_scoped(scope) {
    ExitFailure(cause) =>
      match cause.find_error_option() {
        Some(Sql(e)) => {
          inspect(e.reason().tag(), content="ConnectionError")
          assert_eq(@SqlPg.PgLayerError::Sql(e).message(), "unreachable")
        }
        other => fail("expected a SQL error, got \{@debug.to_string(other)}")
      }
    ExitSuccess(_) => fail("expected the layer to fail")
  }
  ignore(scope.close_sequential(Succeeded, 1000))
}
