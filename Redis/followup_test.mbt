/// - **Overlay**: unit — Subscribe reconnect and scoped lock-refresh daemon tests over fake sockets.

///|
fn recode_pubsub_message(channel : String, message : String) -> Bytes {
  recode(
    @Redis.RedisValue::Array([
      @Redis.RedisValue::Bulk(@utf8.encode("message")),
      @Redis.RedisValue::Bulk(@utf8.encode(channel)),
      @Redis.RedisValue::Bulk(@utf8.encode(message)),
    ]),
  )
}

///|
fn recode_subscribe_ack(channel : String) -> Bytes {
  recode(
    @Redis.RedisValue::Array([
      @Redis.RedisValue::Bulk(@utf8.encode("subscribe")),
      @Redis.RedisValue::Bulk(@utf8.encode(channel)),
      @Redis.RedisValue::Integer(1L),
    ]),
  )
}

///|
async fn read_one_command(
  socket : @Net.Socket,
  reader : @Redis.RespReader,
) -> Array[Bytes]? noraise {
  while !socket.is_closed() {
    let cmd = parse_command(reader) catch { _ => return None }
    match cmd {
      Some(args) => return Some(args)
      None =>
        match socket.read() {
          Success(Some(chunk)) => reader.feed(chunk)
          _ => return None
        }
    }
  }
  None
}

///|
async fn pubsub_handshake(
  socket : @Net.Socket,
  reader : @Redis.RespReader,
) -> String? noraise {
  while true {
    match read_one_command(socket, reader) {
      None => return None
      Some(args) => {
        let cmd = arg_text(args, 0).to_upper()
        match cmd {
          "SUBSCRIBE" => {
            let channel = arg_text(args, 1)
            match socket.write(recode_subscribe_ack(channel)) {
              Success(_) => return Some(channel)
              _ => return None
            }
          }
          "AUTH" | "SELECT" =>
            match socket.write(recode(@Redis.RedisValue::Simple("OK"))) {
              Success(_) => ()
              _ => return None
            }
          "PING" =>
            match socket.write(recode(@Redis.RedisValue::Simple("PONG"))) {
              Success(_) => ()
              _ => return None
            }
          _ =>
            match
              socket.write(
                recode(@Redis.RedisValue::Error("ERR unexpected \{cmd}")),
              ) {
              Success(_) => ()
              _ => return None
            }
        }
      }
    }
  }
  None
}

///|
fn expect_msg(
  o : @Concurrent.Outcome[@Redis.RedisMessage, @Redis.RedisError],
) -> @Redis.RedisMessage raise {
  match o {
    Success(v) => v
    Failure(e) => fail(e.message())
    FailureWithCleanup(e, _) => fail(e.message())
    Interrupted(_) => fail("interrupted")
    InterruptedWithCleanup(_) => fail("interrupted")
    Defect(d) => fail(d.message)
  }
}

///|
async test "subscribe take reconnects after a disconnect and receives a later message" {
  @async.with_task_group(tg => {
    let connections : Ref[Int32] = { val: 0, }
    let transport : @Redis.RedisTransport = _config => {
      let (client, server) = @Net.Socket::pair()
      connections.val = connections.val + 1
      let n = connections.val
      tg.spawn_bg(() => {
        let reader = @Redis.RespReader::new()
        match pubsub_handshake(server, reader) {
          None => ()
          Some(channel) =>
            if n == 1 {
              ignore(server.write(recode_pubsub_message(channel, "first")))
              server.close()
            } else {
              ignore(server.write(recode_pubsub_message(channel, "second")))
              while !server.is_closed() {
                match server.read() {
                  Success(None) => break
                  Success(Some(_)) => ()
                  _ => break
                }
              }
            }
        }
        server.close()
      })
      Success(client)
    }
    let redis = @Redis.Redis::make(@Redis.RedisConfig::make(), transport~)
    let scope = @Async.AsyncScope::new()
    let sub = match redis.subscribe("ch", scope) {
      Success(s) => s
      Failure(e) => fail(e.message())
      FailureWithCleanup(e, _) => fail(e.message())
      Interrupted(_) => fail("interrupted")
      InterruptedWithCleanup(_) => fail("interrupted")
      Defect(d) => fail(d.message)
    }
    let first = expect_msg(sub.take())
    assert_eq(first.channel, "ch")
    assert_eq(first.message, "first")
    let second = expect_msg(sub.take())
    assert_eq(second.channel, "ch")
    assert_eq(second.message, "second")
    assert_true(connections.val >= 2)
    ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
    redis.close()
  })
}

///|
async test "subscribe take returns promptly when the scope closes during reconnect backoff" {
  @async.with_task_group(tg => {
    let transport : @Redis.RedisTransport = _config => {
      let (client, server) = @Net.Socket::pair()
      tg.spawn_bg(() => {
        let reader = @Redis.RespReader::new()
        match pubsub_handshake(server, reader) {
          None => ()
          Some(_) => server.close()
        }
        server.close()
      })
      Success(client)
    }
    let redis = @Redis.Redis::make(@Redis.RedisConfig::make(), transport~)
    let scope = @Async.AsyncScope::new()
    let sub = match redis.subscribe("ch", scope) {
      Success(s) => s
      Failure(e) => fail(e.message())
      FailureWithCleanup(e, _) => fail(e.message())
      Interrupted(_) => fail("interrupted")
      InterruptedWithCleanup(_) => fail("interrupted")
      Defect(d) => fail(d.message)
    }
    let finished : Ref[Bool] = { val: false, }
    tg.spawn_bg(() => {
      ignore(sub.take())
      finished.val = true
    })
    ignore(@async.sleep(20))
    ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
    let done = @async.with_timeout_opt(1500, () => {
      while !finished.val {
        ignore(@async.sleep(10))
      }
    }) catch {
      _ => None
    }
    assert_eq(
      done,
      Some(()),
      msg="take hung after the subscription scope closed",
    )
    assert_true(finished.val)
    redis.close()
  })
}

///|
priv struct FakeQueueRedis {
  scripts : Map[String, String]
  payloads : Array[String]
  mut expire_count : Int32
}

///|
fn FakeQueueRedis::new() -> Ref[FakeQueueRedis] {
  { val: { scripts: Map([]), payloads: [], expire_count: 0, }, }
}

///|
fn fake_queue_handle(
  store : Ref[FakeQueueRedis],
  args : Array[Bytes],
) -> @Redis.RedisValue {
  if args.is_empty() {
    return @Redis.RedisValue::Error("ERR empty command")
  }
  let cmd = arg_text(args, 0).to_upper()
  match cmd {
    "PING" => @Redis.RedisValue::Simple("PONG")
    "AUTH" | "SELECT" => @Redis.RedisValue::Simple("OK")
    "RPUSH" => {
      if args.length() >= 3 {
        store.val.payloads.push(arg_text(args, 2))
      }
      @Redis.RedisValue::Integer(store.val.payloads.length().to_int64())
    }
    "SCRIPT" =>
      if arg_text(args, 1).to_upper() == "LOAD" && args.length() >= 3 {
        let lua = arg_text(args, 2)
        let sha = @Redis.lua_sha1(lua)
        store.val.scripts[sha] = lua
        @Redis.RedisValue::Bulk(@utf8.encode(sha))
      } else {
        @Redis.RedisValue::Error("ERR unknown SCRIPT subcommand")
      }
    "EVALSHA" => {
      let sha = arg_text(args, 1)
      match store.val.scripts.get(sha) {
        None =>
          @Redis.RedisValue::Error(
            "NOSCRIPT No matching script. Please use EVAL.",
          )
        Some(lua) => fake_queue_eval(store, lua)
      }
    }
    _ => @Redis.RedisValue::Error("ERR unknown command '\{cmd}'")
  }
}

///|
fn fake_queue_eval(
  store : Ref[FakeQueueRedis],
  lua : String,
) -> @Redis.RedisValue {
  if lua.contains("a lapsed lock can be recreated") {
    store.val.expire_count = store.val.expire_count + 1
    return @Redis.RedisValue::Integer(1L)
  }
  if lua.contains("local lock_prefix = ARGV[1]") {
    if store.val.payloads.is_empty() {
      return @Redis.RedisValue::Null
    }
    let payload = store.val.payloads.remove(0)
    return @Redis.RedisValue::Array([
      @Redis.RedisValue::Bulk(@utf8.encode(payload)),
      @Redis.RedisValue::Integer(1L),
      @Redis.RedisValue::Bulk(@utf8.encode("effectq:lock:test:1")),
    ])
  }
  if lua.contains("recovery revokes ownership") {
    return @Redis.RedisValue::Integer(0L)
  }
  @Redis.RedisValue::Simple("OK")
}

///|
async fn fake_queue_serve(
  socket : @Net.Socket,
  store : Ref[FakeQueueRedis],
) -> Unit noraise {
  let reader = @Redis.RespReader::new()
  while !socket.is_closed() {
    match socket.read() {
      Success(None) => break
      Success(Some(chunk)) => {
        reader.feed(chunk)
        while true {
          let cmd = parse_command(reader) catch { _ => break }
          match cmd {
            None => break
            Some(args) => {
              let reply = recode(fake_queue_handle(store, args))
              ignore(socket.write(reply))
            }
          }
        }
      }
      _ => break
    }
  }
  socket.close()
}

///|
async test "lock-refresh daemon expires active locks between polls when scope and group are set" {
  @async.with_task_group(tg => {
    let store = FakeQueueRedis::new()
    let transport : @Redis.RedisTransport = _config => {
      let (client, server) = @Net.Socket::pair()
      tg.spawn_bg(() => fake_queue_serve(server, store))
      Success(client)
    }
    let redis = @Redis.Redis::make(
      @Redis.RedisConfig::make(max_connections=2, min_connections=0),
      transport~,
    )
    let scope = @Async.AsyncScope::new()
    let qstore = @Redis.PersistedQueueRedis::make_store_redis(
      redis,
      prefix="effectq:",
      lock_refresh_interval=@Concurrent.Duration::millis(40L),
      lock_expiration=@Concurrent.Duration::millis(500L),
      scope~,
      group=tg,
    )
    expect_store(
      qstore.offer({
        name: "jobs",
        id: "e1",
        element: "payload",
        is_custom_id: false,
        delay: None,
        deduplicate: @Persistence.PersistedQueueDeduplicate::UntilRemoved,
      }),
    )
    match expect_store(qstore.poll("jobs", max_attempts=3)) {
      Some(claim) => {
        assert_eq(claim.id, "e1")
        assert_eq(claim.element, "payload")
      }
      None => fail("expected a claim")
    }
    assert_eq(store.val.expire_count, 0)
    let saw = @async.with_timeout_opt(800, () => {
      while store.val.expire_count < 1 {
        ignore(@async.sleep(10))
      }
    }) catch {
      _ => None
    }
    assert_eq(saw, Some(()), msg="lock-refresh daemon did not run expire-all")
    assert_true(store.val.expire_count >= 1)
    ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
    let after_close = store.val.expire_count
    ignore(@async.sleep(120))
    assert_eq(
      store.val.expire_count,
      after_close,
      msg="lock-refresh daemon kept running after the scope closed",
    )
    redis.close()
  })
}
