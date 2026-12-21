/// - **Overlay**: unit — Fake-socket Redis client tests (PING, GET/SET, AUTH, EVALSHA).

///|
priv struct FakeRedis {
  kv : Map[String, Bytes]
  scripts : Map[String, String]
  mut authed : Bool
  password : String?
}

///|
fn FakeRedis::new(password? : String) -> Ref[FakeRedis] {
  {
    val: { kv: Map([]), scripts: Map([]), authed: password is None, password, },
  }
}

///|
fn recode(value : @Redis.RedisValue) -> Bytes {
  match value {
    @Redis.RedisValue::Simple(s) => @utf8.encode("+" + s + "\r\n")
    @Redis.RedisValue::Error(s) => @utf8.encode("-" + s + "\r\n")
    @Redis.RedisValue::Integer(n) => @utf8.encode(":" + n.to_string() + "\r\n")
    @Redis.RedisValue::Null => @utf8.encode("$-1\r\n")
    @Redis.RedisValue::Bulk(b) => {
      let buf = @buffer.Buffer()
      buf.write_string_utf8("$" + b.length().to_string() + "\r\n")
      buf.write_bytesview(b)
      buf.write_string_utf8("\r\n")
      buf.to_bytes()
    }
    @Redis.RedisValue::Array(items) => {
      let buf = @buffer.Buffer()
      buf.write_string_utf8("*" + items.length().to_string() + "\r\n")
      for item in items {
        buf.write_bytesview(recode(item))
      }
      buf.to_bytes()
    }
  }
}

///|
fn arg_text(args : Array[Bytes], i : Int32) -> String {
  if i < 0 || i >= args.length() {
    return ""
  }
  @utf8.decode(args[i]) catch {
    _ => ""
  }
}

///|
fn fake_handle(
  store : Ref[FakeRedis],
  args : Array[Bytes],
) -> @Redis.RedisValue {
  if args.is_empty() {
    return @Redis.RedisValue::Error("ERR empty command")
  }
  let cmd = arg_text(args, 0).to_upper()
  if !store.val.authed && cmd != "AUTH" && cmd != "PING" {
    return @Redis.RedisValue::Error("NOAUTH Authentication required.")
  }
  match cmd {
    "PING" =>
      if args.length() > 1 {
        @Redis.RedisValue::Bulk(args[1])
      } else {
        @Redis.RedisValue::Simple("PONG")
      }
    "ECHO" =>
      if args.length() > 1 {
        @Redis.RedisValue::Bulk(args[1])
      } else {
        @Redis.RedisValue::Error("ERR wrong number of arguments")
      }
    "AUTH" => {
      let pass = if args.length() == 3 {
        arg_text(args, 2)
      } else {
        arg_text(args, 1)
      }
      match store.val.password {
        Some(expected) =>
          if pass == expected {
            store.val.authed = true
            @Redis.RedisValue::Simple("OK")
          } else {
            @Redis.RedisValue::Error("WRONGPASS invalid username-password pair")
          }
        None => {
          store.val.authed = true
          @Redis.RedisValue::Simple("OK")
        }
      }
    }
    "SELECT" => @Redis.RedisValue::Simple("OK")
    "GET" =>
      match store.val.kv.get(arg_text(args, 1)) {
        Some(b) => @Redis.RedisValue::Bulk(b)
        None => @Redis.RedisValue::Null
      }
    "SET" =>
      if args.length() >= 3 {
        store.val.kv[arg_text(args, 1)] = args[2]
        @Redis.RedisValue::Simple("OK")
      } else {
        @Redis.RedisValue::Error("ERR wrong number of arguments")
      }
    "DEL" => {
      let mut n = 0L
      for i in 1..<args.length() {
        if store.val.kv.remove_and_get(arg_text(args, i)) is Some(_) {
          n = n + 1L
        }
      }
      @Redis.RedisValue::Integer(n)
    }
    "MGET" => {
      let out : Array[@Redis.RedisValue] = []
      for i in 1..<args.length() {
        match store.val.kv.get(arg_text(args, i)) {
          Some(b) => out.push(@Redis.RedisValue::Bulk(b))
          None => out.push(@Redis.RedisValue::Null)
        }
      }
      @Redis.RedisValue::Array(out)
    }
    "SCAN" => {
      let keys : Array[@Redis.RedisValue] = []
      for k, _ in store.val.kv {
        keys.push(@Redis.RedisValue::Bulk(@utf8.encode(k)))
      }
      @Redis.RedisValue::Array([
        @Redis.RedisValue::Bulk(@utf8.encode("0")),
        @Redis.RedisValue::Array(keys),
      ])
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
        Some(lua) => fake_eval(store, lua, args)
      }
    }
    "EVAL" => fake_eval(store, arg_text(args, 1), args)
    _ => @Redis.RedisValue::Error("ERR unknown command '\{cmd}'")
  }
}

///|
fn fake_eval(
  store : Ref[FakeRedis],
  lua : String,
  args : Array[Bytes],
) -> @Redis.RedisValue {
  if lua == @Redis.lua_cas() {
    let key = arg_text(args, 3)
    let has_exp = arg_text(args, 4) == "1"
    let exp = if args.length() > 5 { args[5] } else { b"" }
    let has_new = arg_text(args, 6) == "1"
    let nv = if args.length() > 7 { args[7] } else { b"" }
    let cur = store.val.kv.get(key)
    let has_cur = cur is Some(_)
    if has_cur != has_exp {
      return @Redis.RedisValue::Integer(0L)
    }
    if has_exp && cur.unwrap() != exp {
      return @Redis.RedisValue::Integer(0L)
    }
    if has_new {
      store.val.kv[key] = nv
    } else {
      ignore(store.val.kv.remove_and_get(key))
    }
    @Redis.RedisValue::Integer(1L)
  } else {
    @Redis.RedisValue::Error("ERR unsupported script in fake Redis")
  }
}

///|
fn parse_command(
  reader : @Redis.RespReader,
) -> Array[Bytes]? raise @Redis.RedisError {
  match reader.next() {
    None => None
    Some(@Redis.RedisValue::Array(items)) => {
      let out : Array[Bytes] = []
      for item in items {
        match item {
          @Redis.RedisValue::Bulk(b) => out.push(b)
          @Redis.RedisValue::Simple(s) => out.push(@utf8.encode(s))
          @Redis.RedisValue::Integer(n) => out.push(@utf8.encode(n.to_string()))
          _ => ()
        }
      }
      Some(out)
    }
    Some(_) => None
  }
}

///|
async fn fake_serve(
  socket : @Net.Socket,
  store : Ref[FakeRedis],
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
              let reply = recode(fake_handle(store, args))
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
fn expect_val(
  o : @Concurrent.Outcome[@Redis.RedisValue, @Redis.RedisError],
) -> @Redis.RedisValue raise {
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
fn[A] expect_store(
  o : @Concurrent.Outcome[A, @Persistence.StoreError],
) -> A raise {
  match o {
    Success(v) => v
    Failure(e) => fail(@debug.to_string(e))
    FailureWithCleanup(e, _) => fail(@debug.to_string(e))
    Interrupted(_) => fail("interrupted")
    InterruptedWithCleanup(_) => fail("interrupted")
    Defect(d) => fail(d.message)
  }
}

///|
async test "client PING, SET, GET, and DEL over a fake socket" {
  @async.with_task_group(tg => {
    let store = FakeRedis::new()
    let transport : @Redis.RedisTransport = _config => {
      let (client, server) = @Net.Socket::pair()
      tg.spawn_bg(() => fake_serve(server, store))
      Success(client)
    }
    let redis = @Redis.Redis::make(
      @Redis.RedisConfig::make(max_connections=2, min_connections=0),
      transport~,
    )
    assert_eq(expect_val(redis.send("PING")), @Redis.RedisValue::Simple("PONG"))
    assert_eq(
      expect_val(redis.send("SET", args=["k", "v"])),
      @Redis.RedisValue::Simple("OK"),
    )
    assert_eq(
      expect_val(redis.send("GET", args=["k"])),
      @Redis.RedisValue::Bulk(@utf8.encode("v")),
    )
    assert_eq(
      expect_val(redis.send("DEL", args=["k"])),
      @Redis.RedisValue::Integer(1L),
    )
    assert_eq(
      expect_val(redis.send("GET", args=["k"])),
      @Redis.RedisValue::Null,
    )
    redis.close()
  })
}

///|
async test "client AUTH handshake and SCRIPT LOAD / EVALSHA CAS" {
  @async.with_task_group(tg => {
    let store = FakeRedis::new(password="secret")
    let transport : @Redis.RedisTransport = _config => {
      let (client, server) = @Net.Socket::pair()
      tg.spawn_bg(() => fake_serve(server, store))
      Success(client)
    }
    let redis = @Redis.Redis::make(
      @Redis.RedisConfig::make(password="secret", max_connections=1),
      transport~,
    )
    assert_eq(expect_val(redis.send("PING")), @Redis.RedisValue::Simple("PONG"))
    let kv = redis.key_value_store(prefix="p:")
    expect_store(kv.set("a", "1"))
    assert_eq(expect_store(kv.get("a")), Some("1"))
    assert_eq(
      expect_store(
        kv.compare_and_set("a", expected=Some("1"), new_value=Some("2")),
      ),
      true,
    )
    assert_eq(expect_store(kv.get("a")), Some("2"))
    assert_eq(
      expect_store(
        kv.compare_and_set("a", expected=Some("nope"), new_value=Some("3")),
      ),
      false,
    )
    assert_eq(expect_store(kv.get("a")), Some("2"))
    redis.close()
  })
}

///|
async test "client reserve sends on a dedicated connection" {
  @async.with_task_group(tg => {
    let store = FakeRedis::new()
    let transport : @Redis.RedisTransport = _config => {
      let (client, server) = @Net.Socket::pair()
      tg.spawn_bg(() => fake_serve(server, store))
      Success(client)
    }
    let redis = @Redis.Redis::make(@Redis.RedisConfig::make(), transport~)
    let scope = @Async.AsyncScope::new()
    match redis.reserve(scope) {
      Success(conn) => {
        assert_eq(
          expect_val(conn.send("PING")),
          @Redis.RedisValue::Simple("PONG"),
        )
        ignore(expect_val(conn.send("SET", args=["r", "1"])))
      }
      Failure(e) => fail(e.message())
      FailureWithCleanup(e, _) => fail(e.message())
      Interrupted(_) => fail("interrupted")
      InterruptedWithCleanup(_) => fail("interrupted")
      Defect(d) => fail(d.message)
    }
    ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
    redis.close()
  })
}

///|
test "lua_sha1 is stable for the CAS script" {
  let sha = @Redis.lua_sha1(@Redis.lua_cas())
  assert_eq(sha.length(), 40)
  assert_eq(sha, @Redis.lua_sha1(@Redis.lua_cas()))
}

///|
async test "NOSCRIPT reloads and retries without invalidating the connection" {
  @async.with_task_group(tg => {
    let store = FakeRedis::new()
    let connects : Ref[Int32] = { val: 0, }
    let transport : @Redis.RedisTransport = _config => {
      connects.val = connects.val + 1
      let (client, server) = @Net.Socket::pair()
      tg.spawn_bg(() => fake_serve(server, store))
      Success(client)
    }
    let redis = @Redis.Redis::make(
      @Redis.RedisConfig::make(max_connections=1, min_connections=0),
      transport~,
    )
    // First eval hits NOSCRIPT on FakeRedis, reloads via SCRIPT LOAD, and
    // retries on the exact same connection.
    assert_eq(
      expect_val(
        redis.eval(
          @Redis.redis_script(@Redis.lua_cas(), number_of_keys=1),
          keys=["k"],
          args=["0", "", "1", "v1"],
        ),
      ),
      @Redis.RedisValue::Integer(1L),
    )
    assert_eq(connects.val, 1)

    // Simulate Redis SCRIPT FLUSH: redis_cas must also reload and retry once
    // without closing/reopening the connection.
    let kv = redis.key_value_store(prefix="")
    assert_eq(
      expect_store(
        kv.compare_and_set("k", expected=Some("v1"), new_value=Some("v2")),
      ),
      true,
    )
    store.val.scripts.clear()
    assert_eq(
      expect_store(
        kv.compare_and_set("k", expected=Some("v2"), new_value=Some("v3")),
      ),
      true,
    )
    assert_eq(expect_store(kv.get("k")), Some("v3"))
    assert_eq(connects.val, 1)

    // Also verify Connection::eval on a reserved connection survives SCRIPT FLUSH.
    let scope = @Async.AsyncScope::new()
    match redis.reserve(scope) {
      Success(conn) => {
        store.val.scripts.clear()
        assert_eq(
          expect_val(
            conn.eval(
              @Redis.redis_script(@Redis.lua_cas(), number_of_keys=1),
              keys=["k"],
              args=["1", "v3", "1", "v4"],
            ),
          ),
          @Redis.RedisValue::Integer(1L),
        )
        assert_eq(
          expect_val(conn.send("GET", args=["k"])),
          @Redis.RedisValue::Bulk(@utf8.encode("v4")),
        )
      }
      _ => fail("expected reserved connection")
    }
    ignore(scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 1000))
    redis.close()
  })
}
