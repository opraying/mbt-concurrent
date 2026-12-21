/// - **Overlay**: unit — Redis URL parsing and key-escaping helpers.

///|
fn must_from_url(url : String) -> @Redis.RedisConfig raise {
  @Redis.RedisConfig::from_url(url) catch {
    e => fail(e.message())
  }
}

///|
test "from_url parses redis:// host port db and password" {
  let cfg = must_from_url("redis://:s3cret@127.0.0.1:6380/2")
  assert_eq(cfg.host, "127.0.0.1")
  assert_eq(cfg.port, 6380)
  assert_eq(cfg.database, 2)
  assert_eq(cfg.password, Some("s3cret"))
  assert_eq(cfg.username, None)
  assert_eq(cfg.tls, false)
}

///|
test "from_url parses ACL username and query options" {
  let cfg = must_from_url(
    "redis://alice:pw@example.com/0?max_connections=4&connect_timeout=3&db=5",
  )
  assert_eq(cfg.host, "example.com")
  assert_eq(cfg.port, 6379)
  assert_eq(cfg.username, Some("alice"))
  assert_eq(cfg.password, Some("pw"))
  assert_eq(cfg.database, 5)
  assert_eq(cfg.max_connections, 4)
  assert_eq(cfg.connect_timeout_ms, 3000)
}

///|
test "from_url treats rediss:// as TLS" {
  let cfg = must_from_url("rediss://[::1]:6381/1?tls_trust=no_verification")
  assert_eq(cfg.tls, true)
  assert_eq(cfg.host, "::1")
  assert_eq(cfg.port, 6381)
  assert_eq(cfg.database, 1)
  assert_eq(cfg.tls_trust, @Net.TlsTrust::NoVerification)
}

///|
test "from_url rejects a non-redis scheme and a bad port" {
  try {
    ignore(@Redis.RedisConfig::from_url("http://localhost"))
    fail("expected non-redis scheme to fail")
  } catch {
    _ => ()
  }
  try {
    ignore(@Redis.RedisConfig::from_url("redis://localhost:0"))
    fail("expected a bad port to fail")
  } catch {
    _ => ()
  }
}

///|
test "escape_key_segment and store_namespace percent-encode % and :" {
  assert_eq(@Redis.escape_key_segment("a:b%c"), "a%3Ab%25c")
  assert_eq(@Redis.store_namespace("s:1"), "s%3A1:")
}

///|
test "escape_redis_glob escapes glob metacharacters" {
  assert_eq(@Redis.escape_redis_glob("a*b?c[d]\\e"), "a\\*b\\?c\\[d\\]\\\\e")
}

///|
test "is_noscript detects a NOSCRIPT command error" {
  assert_eq(
    @Redis.RedisError::Command("NOSCRIPT No matching script.").is_noscript(),
    true,
  )
  assert_eq(@Redis.RedisError::Connection("down").is_noscript(), false)
}

///|
test "from_url keeps a literal plus in the userinfo password" {
  let cfg = must_from_url("redis://:p@ss+word@127.0.0.1:6379/0")
  assert_eq(cfg.password, Some("p@ss+word"))
  assert_eq(cfg.username, None)
  let query = must_from_url("redis://127.0.0.1/0?password=p@ss+word")
  assert_eq(query.password, Some("p@ss word"))
}

///|
test "RedisConfig Debug output redacts password" {
  let cfg = @Redis.RedisConfig::make(password="super-secret-pw")
  let dbg = @debug.to_string(cfg)
  assert_true(dbg.contains("<redacted>"))
  assert_false(dbg.contains("super-secret-pw"))
  let no_pw = @Redis.RedisConfig::make()
  let dbg_none = @debug.to_string(no_pw)
  assert_true(dbg_none.contains("password: None"))
}

///|
test "from_url rejects out-of-range db, min_connections, and connect_timeout overflow" {
  for
    bad_url in [
      "redis://127.0.0.1/3000000000", "redis://127.0.0.1?db=3000000000", "redis://127.0.0.1?min_connections=3000000000",
      "redis://127.0.0.1?connect_timeout=2147484",
    ] {
    try {
      ignore(@Redis.RedisConfig::from_url(bad_url))
      fail("expected invalid URL to fail: " + bad_url)
    } catch {
      _ => ()
    }
  }
  let ok_cfg = must_from_url("redis://127.0.0.1?connect_timeout=2147483")
  assert_eq(ok_cfg.connect_timeout_ms, 2147483000)
}
