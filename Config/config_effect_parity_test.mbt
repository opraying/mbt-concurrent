///|
test "ConfigProvider::or_else does not fall back after SourceUnavailable" {
  let primary = @Config.ConfigProvider::make(_path => {
    Err(@Config.ConfigError::SourceUnavailable("io down"))
  })
  let fallback = @Config.ConfigProvider::from_env_record({ "KEY": "fallback" })
  let provider = primary.or_else(fallback)
  assert_eq(
    @Config.Config::string("KEY").load(provider),
    Err(@Config.ConfigError::SourceUnavailable("io down")),
  )
  assert_eq(
    @Config.Config::string_array("KEY").load(provider),
    Err(@Config.ConfigError::SourceUnavailable("io down")),
  )
  assert_eq(
    @Config.Config::map_of("KEY").load(provider),
    Err(@Config.ConfigError::SourceUnavailable("io down")),
  )
}

///|
test "ConfigProvider::or_else does not evaluate fallback when primary finds a node" {
  let primary = @Config.ConfigProvider::from_unknown({ "KEY": "primary" })
  let fallback = @Config.ConfigProvider::make(_path => {
    Err(@Config.ConfigError::SourceUnavailable("fallback evaluated"))
  })
  let provider = primary.or_else(fallback)
  assert_eq(@Config.Config::string("KEY").load(provider), Ok("primary"))
}

///|
test "ConfigProvider::or_else distributes map_input and nested over both operands" {
  let primary = @Config.ConfigProvider::from_env_record({
    "prefix_SUFFIX_KEY_SUFFIX": "primary",
  }).nested("prefix")
  let fallback = @Config.ConfigProvider::from_env_record({
    "fallback_SUFFIX_KEY_SUFFIX": "fallback",
    "fallback_SUFFIX_OTHER_SUFFIX": "fallback",
  }).nested("fallback")
  let provider = primary
    .or_else(fallback)
    .map_input(path => path.map(seg => "\{seg}_SUFFIX"))
  assert_eq(@Config.Config::string("KEY").load(provider), Ok("primary"))
  assert_eq(@Config.Config::string("OTHER").load(provider), Ok("fallback"))

  // Distribute nested over operands with independent transforms.
  let p1 = @Config.ConfigProvider::from_env_record({
    "app_DATABASE_HOST": "from-primary",
  }).constant_case()
  let p2 = @Config.ConfigProvider::from_env_record({
    "app_PORT": "from-fallback",
  })
  let combined = p1.or_else(p2).nested("app")
  assert_eq(
    @Config.Config::string("databaseHost").load(combined),
    Ok("from-primary"),
  )
  assert_eq(@Config.Config::string("PORT").load(combined), Ok("from-fallback"))
}

///|
test "ConfigProvider::or_else falls back on empty string when not preserved" {
  let primary = @Config.ConfigProvider::from_env_record({ "KEY": "" })
  let fallback = @Config.ConfigProvider::from_unknown({ "KEY": "fallback" })
  let provider = primary.or_else(fallback)
  assert_eq(@Config.Config::string("KEY").load(provider), Ok("fallback"))
}

///|
test "Config::or_else falls back on every error, as Effect Config.orElse does" {
  let src_err_provider = @Config.ConfigProvider::make(_path => {
    Err(@Config.ConfigError::SourceUnavailable("backend down"))
  })
  let cfg_with_fallback = @Config.Config::string("HOST").or_else(
    @Config.Config::succeed("localhost"),
  )
  assert_eq(cfg_with_fallback.load(src_err_provider), Ok("localhost"))

  // Invalid data falls back too.
  let bad_int_provider = @Config.ConfigProvider::from_env_record({
    "PORT": "not-a-number",
    "BACKUP_PORT": "8080",
  })
  let port_cfg = @Config.Config::int("PORT").or_else(
    @Config.Config::int("BACKUP_PORT"),
  )
  assert_eq(port_cfg.load(bad_int_provider), Ok(8080))

  // Missing key recovers via fallback.
  let missing_provider = @Config.ConfigProvider::from_env_record({
    "BACKUP_PORT": "8080",
  })
  assert_eq(port_cfg.load(missing_provider), Ok(8080))

  // When both fail, the error keeps both attempts and is absent exactly when
  // the fallback is: with_default recovers it only then.
  let only_bad = @Config.ConfigProvider::from_env_record({ "PORT": "x" })
  assert_true(
    port_cfg.load(only_bad)
    is Err(@Config.ConfigError::Or(InvalidData(_, _), Missing(_, _))),
  )
  assert_eq(port_cfg.with_default(1).load(only_bad), Ok(1))
  let both_bad = @Config.ConfigProvider::from_env_record({
    "PORT": "x",
    "BACKUP_PORT": "y",
  })
  assert_true(
    port_cfg.with_default(1).load(both_bad)
    is Err(@Config.ConfigError::Or(InvalidData(_, _), InvalidData(_, _))),
  )
}

///|
test "Config scalars treat a structured node as absent; containers report missing children as invalid" {
  let p = @Config.ConfigProvider::from_unknown({
    "obj": { "a": "1" },
    "arr": ["x"],
    "sparse": ["1", null],
  })
  assert_true(@Config.Config::string("obj").load(p) is Err(Missing(_, _)))
  assert_eq(@Config.Config::int("arr").with_default(7).load(p), Ok(7))
  assert_eq(@Config.Config::string("arr").option().load(p), Ok(None))
  // A record is not an array (absent); an array element that is null is
  // invalid because the array itself exists.
  assert_true(@Config.Config::string_array("obj").load(p) is Err(Missing(_, _)))
  assert_true(
    @Config.Config::array_of("sparse", @Config.Config::int("")).load(p)
    is Err(InvalidData(_, _)),
  )
  // Env: a gap in the indices is invalid, and a value at the key itself wins
  // over indexed children.
  let env = @Config.ConfigProvider::from_env(env={ "K_1": "b" })
  assert_true(
    @Config.Config::string_array("K").load(env) is Err(InvalidData(_, _)),
  )
  let both = @Config.ConfigProvider::from_env(env={ "K": "x,y", "K_0": "a" })
  assert_eq(@Config.Config::string_array("K").load(both), Ok(["x", "y"]))
  // A record entry that is itself a record is invalid for a string value.
  let rec = @Config.ConfigProvider::from_env(env={ "K_a_b": "1" })
  assert_true(
    @Config.Config::record_of("K", @Config.Config::string("")).load(rec)
    is Err(InvalidData(_, _)),
  )
}

///|
test "Config numeric edge cases follow Effect" {
  let p = @Config.ConfigProvider::from_unknown({
    "exp": "1e3",
    "frac": "10.0",
    "half": "1.5",
    "hex": "0x10",
    "inf": "Infinity",
    "ninf": "-Infinity",
    "nan": "NaN",
    "zero": "0",
    "max": "65535",
    "dur": "-Infinity",
  })
  assert_eq(@Config.Config::int("exp").load(p), Ok(1000))
  assert_eq(@Config.Config::int("frac").load(p), Ok(10))
  assert_true(@Config.Config::int("half").load(p) is Err(InvalidData(_, _)))
  assert_true(@Config.Config::int("hex").load(p) is Err(InvalidData(_, _)))
  assert_eq(@Config.Config::int64("exp").load(p), Ok(1000L))
  assert_eq(@Config.Config::port("exp").load(p), Ok(1000))
  assert_true(@Config.Config::port("zero").load(p) is Err(InvalidData(_, _)))
  assert_eq(@Config.Config::port("max").load(p), Ok(65535))
  assert_eq(@Config.Config::double("inf").load(p), Ok(1.0 / 0.0))
  assert_eq(@Config.Config::double("ninf").load(p), Ok(-1.0 / 0.0))
  assert_true(@Config.Config::double("nan").load(p) is Ok(n) && n != n)
  assert_true(@Config.Config::finite("inf").load(p) is Err(InvalidData(_, _)))
  assert_true(
    @Config.Config::duration("dur").load(p) is Ok(d) &&
    d == @Concurrent.Duration::negative_infinity(),
  )
}

///|
test "ConfigProvider::map_input composes transformations in FIFO application order" {
  let provider = @Config.ConfigProvider::from_env_record({ "KEY_A_B": "value" })
    .map_input(path => path.map(seg => "\{seg}_A"))
    .map_input(path => path.map(seg => "\{seg}_B"))
  assert_eq(@Config.Config::string("KEY").load(provider), Ok("value"))

  // A later map_input transforms the already-prefixed path.
  let with_leaf = @Config.ConfigProvider::from_env_record({
      "app_KEY_leaf": "v",
    })
    .nested("app")
    .map_input(path => [..path, "leaf"])
  assert_eq(@Config.Config::string("KEY").load(with_leaf), Ok("v"))
}

///|
test "ConfigProvider::constant_case preserves numeric word groups and numeric segments" {
  let env_provider = @Config.ConfigProvider::from_env_record({
    "CONSTANT_CASE": "value1",
    "API_V2_XML": "value2",
    "FIELD2_VALUE": "value3",
  }).constant_case()
  assert_eq(
    @Config.Config::string("constant.case").load(env_provider),
    Ok("value1"),
  )
  assert_eq(
    @Config.Config::string("api-v2 xml").load(env_provider),
    Ok("value2"),
  )
  assert_eq(
    @Config.Config::string("field2Value").load(env_provider),
    Ok("value3"),
  )

  let json_provider = @Config.ConfigProvider::from_unknown({
    "ITEMS": ["value"],
  }).constant_case()
  assert_eq(
    @Config.Config::string("0").nested("items").load(json_provider),
    Ok("value"),
  )
}

///|
test "ConfigProvider::constant_case and nested preserve scoping order" {
  // constant_case before nested: outer prefix "prefix" is NOT re-cased.
  let p_before = @Config.ConfigProvider::from_env_record({
      "prefix_KEY_WITH_DOTS": "v1",
    })
    .constant_case()
    .nested("prefix")
  assert_eq(@Config.Config::string("key.with.dots").load(p_before), Ok("v1"))

  // nested before constant_case: "prefix.with.dots" IS re-cased to PREFIX_WITH_DOTS.
  let p_after = @Config.ConfigProvider::from_env_record({
      "PREFIX_WITH_DOTS_KEY_WITH_DOTS": "v2",
    })
    .nested("prefix.with.dots")
    .constant_case()
  assert_eq(@Config.Config::string("key.with.dots").load(p_after), Ok("v2"))
}

///|
test "ConfigProvider::kebab_case and nested preserve scoping order" {
  // kebab_case before nested: outer prefix "APP" stays uppercase.
  let p_before = @Config.ConfigProvider::from_entries([
      ("APP.http.max-retries", "7"),
    ])
    .kebab_case()
    .nested("APP")
  assert_eq(
    @Config.Config::int("maxRetries").nested("http").load(p_before),
    Ok(7),
  )

  // nested before kebab_case: prefix "MyApp" is converted to "my-app".
  let p_after = @Config.ConfigProvider::from_entries([
      ("my-app.max-retries", "9"),
    ])
    .nested("MyApp")
    .kebab_case()
  assert_eq(@Config.Config::int("maxRetries").load(p_after), Ok(9))
}

///|
test "ConfigProvider::nested composes multiple prefixes as wrappers" {
  let provider = @Config.ConfigProvider::from_env_record({ "b_a_KEY": "value" })
    .nested("a")
    .nested("b")
  assert_eq(@Config.Config::string("KEY").load(provider), Ok("value"))
}

///|
test "ConfigProvider::from_env_record preserves empty path segments (A__B, _A, A_, _)" {
  let p_double = @Config.ConfigProvider::from_env_record({ "A__B": "v1" })
  assert_eq(
    @Config.Config::string("B").nested("").nested("A").load(p_double),
    Ok("v1"),
  )
  assert_eq(@Config.Config::string("A__B").load(p_double), Ok("v1"))

  let p_leading = @Config.ConfigProvider::from_env_record({ "_A": "v2" })
  assert_eq(@Config.Config::string("A").nested("").load(p_leading), Ok("v2"))
  assert_eq(@Config.Config::string("_A").load(p_leading), Ok("v2"))

  let p_trailing = @Config.ConfigProvider::from_env_record({ "A_": "v3" })
  assert_eq(@Config.Config::string("").nested("A").load(p_trailing), Ok("v3"))
  assert_eq(@Config.Config::string("A_").load(p_trailing), Ok("v3"))
  let m_trailing = @Config.Config::map_of("A").load(p_trailing).unwrap()
  assert_eq(m_trailing.get(""), Some("v3"))

  let p_only = @Config.ConfigProvider::from_env_record({ "_": "v4" })
  assert_eq(@Config.Config::string("_").load(p_only), Ok("v4"))
  assert_eq(@Config.Config::string("").nested("").load(p_only), Ok("v4"))
}

///|
test "ConfigProvider::from_env_record handles sparse arrays, leading zeros, and co-located values" {
  let p = @Config.ConfigProvider::from_env_record({
    "A": "root",
    "A_0": "first",
    "A_2": "third",
    "LZ_01": "padded",
    "LZ_1": "plain",
    "NODE": "base",
    "NODE_ENV": "prod",
  })
  // Co-located root + sparse numeric children.
  assert_eq(@Config.Config::string("A").load(p), Ok("root"))
  assert_eq(@Config.Config::string("0").nested("A").load(p), Ok("first"))
  assert_eq(@Config.Config::string("1").nested("A").option().load(p), Ok(None))
  assert_eq(@Config.Config::string("2").nested("A").load(p), Ok("third"))

  // Leading-zero child makes LZ a record rather than an array.
  let lz = @Config.Config::map_of("LZ").load(p).unwrap()
  assert_eq(lz.get("01"), Some("padded"))
  assert_eq(lz.get("1"), Some("plain"))

  // Prefix can be both a value and a container.
  assert_eq(@Config.Config::string("NODE").load(p), Ok("base"))
  assert_eq(@Config.Config::string("ENV").nested("NODE").load(p), Ok("prod"))
  assert_eq(@Config.Config::string("NODE_ENV").load(p), Ok("prod"))
}

///|
test "Config::validate and map_or_fail report full leaf path instead of <root>" {
  let p = @Config.ConfigProvider::from_env_record({
    "port": "-5",
    "db_port": "0",
    "name": "x",
  })
  match
    @Config.Config::int("port").validate("must be > 0", n => n > 0).load(p) {
    Err(InvalidData(["port"], "must be > 0")) => ()
    other =>
      fail(
        "expected InvalidData([\"port\"], ...), got \{@debug.to_string(other)}",
      )
  }

  match
    @Config.Config::int("port")
    .validate("must be > 0", n => n > 0)
    .nested("db")
    .load(p) {
    Err(InvalidData(["db", "port"], "must be > 0")) => ()
    other =>
      fail(
        "expected InvalidData([\"db\", \"port\"], ...), got \{@debug.to_string(other)}",
      )
  }

  match
    @Config.Config::int("port")
    .nested("db")
    .map_or_fail(n => if n > 10 { Ok(n) } else { Err("too low") })
    .load(p) {
    Err(InvalidData(["db", "port"], "too low")) => ()
    other =>
      fail(
        "expected InvalidData([\"db\", \"port\"], ...), got \{@debug.to_string(other)}",
      )
  }

  // Leaf path is preserved across Config::map before validate.
  match
    @Config.Config::string("name")
    .map(s => s.length())
    .validate("too short", len => len >= 3)
    .load(p) {
    Err(InvalidData(["name"], "too short")) => ()
    other =>
      fail(
        "expected InvalidData([\"name\"], ...), got \{@debug.to_string(other)}",
      )
  }
}

///|
test "Config::record_of decodes typed JSON objects, env prefixes, and nested struct records" {
  let json_p = @Config.ConfigProvider::from_unknown({
    "limits": { "api": 100, "web": 250 },
    "empty": {},
  })
  let limits = @Config.Config::record_of("limits", @Config.Config::int(""))
    .load(json_p)
    .unwrap()
  assert_eq(limits.get("api"), Some(100))
  assert_eq(limits.get("web"), Some(250))
  assert_eq(limits.length(), 2)
  assert_eq(
    @Config.Config::record_of("empty", @Config.Config::int(""))
    .load(json_p)
    .unwrap()
    .length(),
    0,
  )

  // Nested structured records from env variables.
  let env_p = @Config.ConfigProvider::from_env_record({
    "SVCS_AUTH_HOST": "auth.local",
    "SVCS_AUTH_PORT": "8081",
    "SVCS_API_HOST": "api.local",
    "SVCS_API_PORT": "8082",
  })
  let svc_cfg = @Config.Config::string("HOST").zip(@Config.Config::int("PORT"))
  let svcs = @Config.Config::record_of("SVCS", svc_cfg).load(env_p).unwrap()
  assert_eq(svcs.get("AUTH"), Some(("auth.local", 8081)))
  assert_eq(svcs.get("API"), Some(("api.local", 8082)))
}

///|
test "Config::record_of decodes delimited key=value strings and accumulates errors" {
  let p = @Config.ConfigProvider::from_env_record({
    "OTEL_RESOURCE_ATTRIBUTES": "service.name=my-svc,service.version=1.0.0",
    "WEIGHTS": "a=10,b=20,c=30",
    "SPACED": " a = 1 ,b=,=3,novalue,c=x=y",
    "BAD_WEIGHTS": "a=bad1,b=bad2",
  })
  let attrs = @Config.Config::record_of(
      "OTEL_RESOURCE_ATTRIBUTES",
      @Config.Config::string(""),
    )
    .load(p)
    .unwrap()
  assert_eq(attrs.get("service.name"), Some("my-svc"))
  assert_eq(attrs.get("service.version"), Some("1.0.0"))

  let weights = @Config.Config::record_of("WEIGHTS", @Config.Config::int(""))
    .load(p)
    .unwrap()
  assert_eq(weights.get("a"), Some(10))
  assert_eq(weights.get("b"), Some(20))
  assert_eq(weights.get("c"), Some(30))

  // Effect's splitKeyValue: no trimming by default, entries without "=" or
  // with an empty key/value are skipped, the value keeps later "=" signs.
  let spaced = @Config.Config::record_of("SPACED", @Config.Config::string(""))
    .load(p)
    .unwrap()
  assert_eq(spaced.to_array(), [(" a ", " 1 "), ("c", "x=y")])
  let trimmed = @Config.Config::record_of(
      "SPACED",
      @Config.Config::string(""),
      trim=true,
      keep_empty_values=true,
    )
    .load(p)
    .unwrap()
  assert_eq(trimmed.to_array(), [("a", "1"), ("b", ""), ("c", "x=y")])

  match
    @Config.Config::record_of("BAD_WEIGHTS", @Config.Config::int("")).load(p) {
    Err(
      And(
        InvalidData(["BAD_WEIGHTS", "a"], _),
        InvalidData(["BAD_WEIGHTS", "b"], _),
      ),
    ) => ()
    other =>
      fail(
        "expected accumulated InvalidData errors, got \{@debug.to_string(other)}",
      )
  }
}

///|
test "ConfigProvider::from_dot_env_contents preserves comments, escapes, and fallback expansion" {
  let d = "$"
  let text = "BASE=prod\n" +
    "TARGET=\{d}{BASE}-\{d}{OVERRIDE:-default}\n" +
    "LITERAL=\\\{d}{BASE}\n" +
    "export QUOTED=\"hello\\nworld\"\n"
  let p = @Config.ConfigProvider::from_dot_env_contents(
    text,
    expand_variables=true,
  )
  assert_eq(@Config.Config::string("TARGET").load(p), Ok("prod-default"))
  assert_eq(@Config.Config::string("LITERAL").load(p), Ok("\{d}{BASE}"))
  assert_eq(@Config.Config::string("QUOTED").load(p), Ok("hello\nworld"))
}

///|
test "Redacted label appears in Show, Debug, and ToJson and survives map" {
  let unlabeled = @Config.Redacted::make("secret")
  assert_eq(unlabeled.label(), None)
  assert_eq(unlabeled.to_string(), "<redacted>")
  assert_eq(@debug.to_string(unlabeled), "\"<redacted>\"")
  assert_eq(unlabeled.to_json(), @json.Json::string("<redacted>"))

  let labeled = @Config.Redacted::make("secret", label="API_KEY")
  assert_eq(labeled.label(), Some("API_KEY"))
  assert_eq(labeled.to_string(), "<redacted:API_KEY>")
  assert_eq("\{labeled}", "<redacted:API_KEY>")
  assert_eq(@debug.to_string(labeled), "\"<redacted:API_KEY>\"")
  assert_eq(labeled.to_json(), @json.Json::string("<redacted:API_KEY>"))

  let mapped = labeled.map(s => s.length())
  assert_eq(mapped.label(), Some("API_KEY"))
  assert_eq(mapped.to_string(), "<redacted:API_KEY>")
  assert_eq(mapped.value(), 6)
}

///|
test "Redacted equals, Eq, Hash, and make_equivalence are safe after wipe_unsafe" {
  let a = @Config.Redacted::make("token-1", label="TOK")
  let b = @Config.Redacted::make("token-1")
  let c = @Config.Redacted::make("token-2")
  assert_true(a == b)
  assert_true(a.equals(b))
  assert_false(a == c)

  // Hash matches equal redacted values.
  let h1 = Hasher()
  Hash::hash_combine(a, h1)
  let h2 = Hasher()
  Hash::hash_combine(b, h2)
  assert_eq(h1.finalize(), h2.finalize())

  // Wipe `a` and verify equality / equivalence never panic.
  assert_true(a.wipe_unsafe())
  assert_false(a.wipe_unsafe())
  assert_false(a == b)
  assert_false(a.equals(b))
  assert_false(b == a)

  let eq = @Config.Redacted::make_equivalence(@Data.Equivalence::from_eq())
  assert_false(eq.equals(a, b))
  assert_true(b.wipe_unsafe())
  assert_true(a == b)
  assert_true(a.equals(b))
  assert_true(eq.equals(a, b))
}
