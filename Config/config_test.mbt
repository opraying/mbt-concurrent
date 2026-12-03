///|
test "Redacted masks secrets in Show and Debug while preserving value and equality" {
  let secret = @Config.Redacted::make("super-secret-token")
  let same = @Config.Redacted::new("super-secret-token")
  let other = @Config.Redacted::make("different-token")

  assert_eq(secret.value(), "super-secret-token")
  assert_true(secret.equals(same))
  assert_eq(secret, same)
  assert_true(secret != other)

  assert_eq("\{secret}", "<redacted>")
  assert_eq(@debug.to_string(secret), "\"<redacted>\"")
  assert_false("\{secret}".contains("super-secret"))
  assert_false(@debug.to_string(secret).contains("super-secret"))

  let mapped = secret.map(s => s.length())
  assert_eq(mapped.value(), 18)
  assert_eq("\{mapped}", "<redacted>")
}

///|
test "ConfigProvider from_entries, constant_case, kebab_case, within, and or_else" {
  let env_provider = @Config.ConfigProvider::from_entries([
    ("DB_MAX_POOL", "32"),
    ("DB_HOST", "pg.internal"),
    ("DB_SSL", "yes"),
    ("DB_TIMEOUT", "2.5 seconds"),
    ("DB_CACHE_SIZE", "64 MiB"),
    ("DB_PASSWORD", "s3cr3t"),
  ]).constant_case()

  let db_cfg = @Config.Config::string("host")
    .zip4(
      @Config.Config::int("maxPool").validate("must be > 0", n => n > 0),
      @Config.Config::bool("ssl"),
      @Config.Config::duration("timeout"),
    )
    .nested("db")

  match env_provider.load(db_cfg) {
    Ok((host, pool, ssl, timeout)) => {
      assert_eq(host, "pg.internal")
      assert_eq(pool, 32)
      assert_true(ssl)
      assert_eq(timeout, @Concurrent.Duration::millis(2500L))
    }
    Err(e) => fail("unexpected config error: \{e.pretty()}")
  }

  let cache_cfg = @Config.Config::byte_size("cacheSize").nested("db")
  assert_eq(env_provider.load(cache_cfg), Ok(@Data.ByteSize::mib(64L)))

  let pw_cfg = @Config.Config::redacted("password").nested("db")
  match env_provider.load(pw_cfg) {
    Ok(pw) => {
      assert_eq(pw.value(), "s3cr3t")
      assert_eq("\{pw}", "<redacted>")
    }
    Err(e) => fail("unexpected error: \{e.pretty()}")
  }

  // kebab_case + within + or_else fallback
  let primary = @Config.ConfigProvider::from_entries([
      ("app.http.max-retries", "5"),
    ])
    .within(["app"][:])
    .kebab_case()
  let defaults = @Config.ConfigProvider::from_entries([
    ("http.max-retries", "2"),
    ("http.port", "8080"),
  ]).kebab_case()
  let merged = primary.or_else(defaults)
  let http_cfg = @Config.Config::int("maxRetries")
    .zip(@Config.Config::int("port"))
    .nested("http")
  assert_eq(merged.load(http_cfg), Ok((5, 8080)))
}

///|
test "ConfigProvider from_json with arrays, maps, and nested objects" {
  let json_root = @json.Json::object(
    Map([
      ("mode", @json.Json::string("prod")),
      ("ratio", @json.Json::number(0.75)),
      (
        "ports",
        @json.Json::array([@json.Json::number(80.0), @json.Json::number(443.0)]),
      ),
      (
        "headers",
        @json.Json::object(
          Map([
            ("x-env", @json.Json::string("staging")),
            ("x-retry", @json.Json::number(3.0)),
          ]),
        ),
      ),
    ]),
  )
  let provider = @Config.ConfigProvider::from_json(json_root)

  assert_eq(
    @Config.Config::literal("mode", ["dev", "prod"][:]).load(provider),
    Ok("prod"),
  )
  assert_eq(@Config.Config::double("ratio").load(provider), Ok(0.75))
  assert_eq(
    @Config.Config::array_of("ports", @Config.Config::int("")).load(provider),
    Ok([80, 443]),
  )
  match @Config.Config::map_of("headers").load(provider) {
    Ok(m) => {
      assert_eq(m.get("x-env"), Some("staging"))
      assert_eq(m.get("x-retry"), Some("3"))
    }
    Err(e) => fail("unexpected map_of error: \{e.pretty()}")
  }
}

///|
test "Config zip/zip3/zip4 error accumulation, option, with_default, and load_exit" {
  let provider = @Config.ConfigProvider::from_entries([
    ("port", "not-a-number"),
    ("tags", "alpha, beta , gamma"),
    ("limit", "100"),
  ])

  let combined = @Config.Config::string("missing_a").zip3(
    @Config.Config::int("port"),
    @Config.Config::int("missing_c"),
  )
  match combined.load(provider) {
    Ok(_) => assert_true(false)
    Err(err) => {
      let pretty = err.pretty()
      assert_true(pretty.contains("missing_a"))
      assert_true(pretty.contains("port"))
      assert_true(pretty.contains("missing_c"))
      assert_true(err is @Config.ConfigError::And(_, _))
    }
  }

  // Missing key resolves via with_default and option, but invalid data still fails
  assert_eq(
    @Config.Config::int("absent").with_default(42).load(provider),
    Ok(42),
  )
  assert_eq(@Config.Config::int("absent").option().load(provider), Ok(None))
  assert_true(
    @Config.Config::int("port").with_default(80).load(provider) is Err(_),
  )
  assert_true(@Config.Config::int("port").option().load(provider) is Err(_))

  // CSV string_array (items are not trimmed, as in Effect) + load_exit
  assert_eq(
    @Config.Config::string_array("tags").load(provider),
    Ok(["alpha", " beta ", " gamma"]),
  )
  let exit_ok = @Config.Config::int64("limit").load_exit(provider)
  assert_true(exit_ok.is_success())
  let exit_err = @Config.Config::int("port").load_exit(provider)
  assert_true(exit_err.is_failure())

  // or_else & map_or_fail
  let fallback_cfg = @Config.Config::int("missing_x").or_else(
    @Config.Config::int("limit"),
  )
  assert_eq(fallback_cfg.load(provider), Ok(100))

  let validated = @Config.Config::int("limit").map_or_fail(n => {
    if n > 200 {
      Ok(n)
    } else {
      Err("limit too small")
    }
  })
  assert_true(
    validated.load(provider) is Err(@Config.ConfigError::InvalidData(_, _)),
  )
}
