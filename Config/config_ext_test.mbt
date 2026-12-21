///|
test "ConfigProvider::make resolves values, lists and records from nodes" {
  let provider = @Config.ConfigProvider::make(path => {
    match path {
      ["host"] => Ok(Some(Value("localhost")))
      ["tags"] => Ok(Some(List(2, None)))
      ["tags", "0"] => Ok(Some(Value("a")))
      ["tags", "1"] => Ok(Some(Value("b")))
      ["db"] => Ok(Some(Record(["user", "pool", "gone"], Some("inline"))))
      ["db", "user"] => Ok(Some(Value("root")))
      ["db", "pool"] => Ok(Some(Value("4")))
      ["boom"] => Err(SourceUnavailable("down"))
      _ => Ok(None)
    }
  })
  assert_eq(@Config.Config::string("host").load(provider), Ok("localhost"))
  assert_eq(@Config.Config::string_array("tags").load(provider), Ok(["a", "b"]))
  assert_eq(@Config.Config::string("db").load(provider), Ok("inline"))
  let m = @Config.Config::map_of("db").load(provider).unwrap()
  assert_eq(m.get("user"), Some("root"))
  assert_eq(m.get("pool"), Some("4"))
  assert_eq(m.get("gone"), None)
  assert_eq(@Config.Config::int("pool").nested("db").load(provider), Ok(4))
  assert_eq(
    @Config.Config::string("boom").load(provider),
    Err(SourceUnavailable("down")),
  )
  match @Config.Config::string("nope").load(provider) {
    Err(Missing(["nope"], _)) => ()
    _ => fail("expected Missing")
  }
}

///|
test "map_input and nested rewrite the path before lookup" {
  let base = @Config.ConfigProvider::from_env_record({
    "APP_DB_HOST": "h",
    "APP_PORT": "8080",
  })
  let upper = base.map_input(path => path.map(s => s.to_upper()))
  assert_eq(
    @Config.Config::string("host").nested("db").nested("app").load(upper),
    Ok("h"),
  )
  let nested = base.nested("APP")
  assert_eq(@Config.Config::port("PORT").load(nested), Ok(8080))
  // map_input composes in FIFO application order (first applied runs first)
  let composed = base
    .map_input(path => ["app", ..path])
    .map_input(path => path.map(s => s.to_upper()))
  assert_eq(@Config.Config::int("port").load(composed), Ok(8080))
}

///|
test "from_env_record follows Effect path, list and empty-string conventions" {
  let env = {
    "DATABASE_HOST": "db.local",
    "DATABASE_PORT": "5432",
    "TAGS_0": "x",
    "TAGS_1": "y",
    "TAGS_2": "z",
    "EMPTY": "",
    "MIXED_0": "n",
    "MIXED_name": "m",
    "PLAIN": "p",
  }
  let p = @Config.ConfigProvider::from_env_record(env)
  assert_eq(
    @Config.Config::string("HOST").nested("DATABASE").load(p),
    Ok("db.local"),
  )
  assert_eq(@Config.Config::port("PORT").nested("DATABASE").load(p), Ok(5432))
  assert_eq(@Config.Config::string_array("TAGS").load(p), Ok(["x", "y", "z"]))
  let db = @Config.Config::map_of("DATABASE").load(p).unwrap()
  assert_eq(db.get("HOST"), Some("db.local"))
  assert_eq(db.get("PORT"), Some("5432"))
  // a mix of numeric and named children is a record, not a list
  let mixed = @Config.Config::map_of("MIXED").load(p).unwrap()
  assert_eq(mixed.get("0"), Some("n"))
  assert_eq(mixed.get("name"), Some("m"))
  // empty strings are missing by default and kept on request
  assert_eq(@Config.Config::string("EMPTY").option().load(p), Ok(None))
  let keep = @Config.ConfigProvider::from_env_record(
    env,
    preserve_empty_strings=true,
  )
  assert_eq(@Config.Config::string("EMPTY").load(keep), Ok(""))
  // the provider snapshots its input
  env["PLAIN"] = "changed"
  assert_eq(@Config.Config::string("PLAIN").load(p), Ok("p"))
  // constant_case composes with the env provider
  assert_eq(
    @Config.Config::string("host").nested("database").load(p.constant_case()),
    Ok("db.local"),
  )
}

///|
test "from_env reads a supplied record or the live process environment" {
  let fixed = @Config.ConfigProvider::from_env(env={ "A_B": "1" })
  assert_eq(@Config.Config::int("B").nested("A").load(fixed), Ok(1))
  @env.set_env_var("MBT_CONCURRENT_CFG_TEST_KEY", "live-value")
  defer @env.unset_env_var("MBT_CONCURRENT_CFG_TEST_KEY")
  let live = @Config.ConfigProvider::from_env()
  assert_eq(
    @Config.Config::string("MBT_CONCURRENT_CFG_TEST_KEY").load(live),
    Ok("live-value"),
  )
  assert_eq(
    @Config.Config::string("KEY")
    .nested("TEST")
    .nested("CFG")
    .nested("CONCURRENT")
    .nested("MBT")
    .load(live),
    Ok("live-value"),
  )
  match @Config.Config::string("MBT_CONCURRENT_DEFINITELY_UNSET").load(live) {
    Err(Missing(_, _)) => ()
    _ => fail("expected Missing")
  }
}

///|
test "parse_dot_env handles quotes, comments, export, colon and multi-line values" {
  let text =
    #|# comment line
    #|BASIC=basic
    #|
    #|export EXPORTED=yes
    #|SPACED =  padded value   # trailing comment
    #|EMPTY=
    #|SINGLE='single # not comment'
    #|DOUBLE="line1\nline2"
    #|BACKTICK=`a 'b' "c"`
    #|COLON: colon value
    #|MULTI="first
    #|second"
    #|ESCAPED="say \"hi\""
    #|RAW_NEWLINE='keep\nraw'
    #|TRAILING="quoted" junk
    #|not a pair
    #|DUP=one
    #|DUP=two
    #|dotted.key-name=ok
  let env = @Config.ConfigProvider::parse_dot_env(text)
  assert_eq(env.get("BASIC"), Some("basic"))
  assert_eq(env.get("EXPORTED"), Some("yes"))
  assert_eq(env.get("SPACED"), Some("padded value"))
  assert_eq(env.get("EMPTY"), Some(""))
  assert_eq(env.get("SINGLE"), Some("single # not comment"))
  assert_eq(env.get("DOUBLE"), Some("line1\nline2"))
  assert_eq(env.get("BACKTICK"), Some("a 'b' \"c\""))
  assert_eq(env.get("COLON"), Some("colon value"))
  assert_eq(env.get("MULTI"), Some("first\nsecond"))
  assert_eq(env.get("ESCAPED"), Some("say \\\"hi\\\""))
  assert_eq(env.get("RAW_NEWLINE"), Some("keep\\nraw"))
  assert_eq(env.get("TRAILING"), Some("\"quoted\" junk"))
  assert_eq(env.get("not"), None)
  assert_eq(env.get("DUP"), Some("two"))
  assert_eq(env.get("dotted.key-name"), Some("ok"))
  // CRLF input parses identically
  let crlf = @Config.ConfigProvider::parse_dot_env("A=1\r\nB=2\rC=3")
  assert_eq(crlf.get("A"), Some("1"))
  assert_eq(crlf.get("B"), Some("2"))
  assert_eq(crlf.get("C"), Some("3"))
}

///|
test "from_dot_env_contents expands references only when asked" {
  let d = "$"
  let text = "HOST=example.com\n" +
    "PORT=8080\n" +
    "URL=http://\{d}{HOST}:\{d}PORT/x\n" +
    "FALLBACK=\{d}{MISSING:-default}\n" +
    "NESTED=\{d}{MISSING:-\{d}{HOST}}\n" +
    "ESCAPED=cost \\\{d}HOST\n" +
    "LOOP_A=\{d}{LOOP_B}\n" +
    "LOOP_B=\{d}{LOOP_A}!\n" +
    "EMPTY=\n" +
    "USE_EMPTY=\{d}{EMPTY:-was-empty}\n"
  let plain = @Config.ConfigProvider::from_dot_env_contents(text)
  assert_eq(
    @Config.Config::string("URL").load(plain),
    Ok("http://\{d}{HOST}:\{d}PORT/x"),
  )
  let p = @Config.ConfigProvider::from_dot_env_contents(
    text,
    expand_variables=true,
  )
  assert_eq(
    @Config.Config::string("URL").load(p),
    Ok("http://example.com:8080/x"),
  )
  assert_eq(@Config.Config::string("FALLBACK").load(p), Ok("default"))
  assert_eq(@Config.Config::string("NESTED").load(p), Ok("example.com"))
  assert_eq(@Config.Config::string("ESCAPED").load(p), Ok("cost \{d}HOST"))
  // cyclic references resolve as unset instead of looping
  assert_eq(@Config.Config::string("LOOP_B").load(p), Ok("!"))
  assert_eq(@Config.Config::string("USE_EMPTY").load(p), Ok("was-empty"))
  // empty values are missing unless preserved
  assert_eq(@Config.Config::string("EMPTY").option().load(p), Ok(None))
  let keep = @Config.ConfigProvider::from_dot_env_contents(
    text,
    preserve_empty_strings=true,
  )
  assert_eq(@Config.Config::string("EMPTY").load(keep), Ok(""))
}

///|
test "from_unknown treats empty strings as missing unless preserved" {
  let json : Json = { "name": "", "port": 80, "inner": { "k": "v" } }
  let p = @Config.ConfigProvider::from_unknown(json)
  assert_eq(
    @Config.Config::string("name").with_default("dflt").load(p),
    Ok("dflt"),
  )
  assert_eq(@Config.Config::int("port").load(p), Ok(80))
  assert_eq(@Config.Config::string("k").nested("inner").load(p), Ok("v"))
  let keep = @Config.ConfigProvider::from_unknown(
    json,
    preserve_empty_strings=true,
  )
  assert_eq(@Config.Config::string("name").load(keep), Ok(""))
}

///|
test "flat_map branches on a loaded value and all accumulates failures" {
  let p = @Config.ConfigProvider::from_env_record({
    "MODE": "prod",
    "PROD_URL": "https://prod",
    "DEV_URL": "http://dev",
    "A": "1",
    "B": "x",
  })
  let url = @Config.Config::string("MODE").flat_map(mode => {
    if mode == "prod" {
      @Config.Config::url("PROD_URL")
    } else {
      @Config.Config::url("DEV_URL")
    }
  })
  assert_eq(url.load(p), Ok("https://prod"))
  match @Config.Config::string("NOPE").flat_map(_ => url).load(p) {
    Err(Missing(["NOPE"], _)) => ()
    _ => fail("expected Missing")
  }
  assert_eq(
    @Config.Config::all([@Config.Config::int("A"), @Config.Config::succeed(7)]).load(
      p,
    ),
    Ok([1, 7]),
  )
  match
    @Config.Config::all([
      @Config.Config::int("A"),
      @Config.Config::int("B"),
      @Config.Config::int("C"),
    ]).load(p) {
    Err(And(InvalidData(["B"], _), Missing(["C"], _))) => ()
    _ => fail("expected accumulated errors")
  }
  let empty : Array[@Config.Config[Int32]] = []
  assert_eq(@Config.Config::all(empty).load(p), Ok([]))
}

///|
test "schema-free primitives validate their domain" {
  let p = @Config.ConfigProvider::from_env_record(
    {
      "PORT": "8080",
      "BIG": "70000",
      "NEG": "-1",
      "ZERO": "0",
      "NAN": "NaN",
      "F": "1.5",
      "LVL": "Warn",
      "BADLVL": "warn",
      "URL": "https://example.com/a?b=1",
      "MAIL": "mailto:a@b.c",
      "NOURL": "example.com",
      "SPACEURL": "http://a b",
      "EMPTYURL": "http://",
      "E": "",
      "D1": "2024-01-15",
      "D2": "2024-01-15T10:30:00Z",
      "D3": "2024-01-15T10:30:00.250+02:00",
      "D4": "1970-01-01T00:00",
      "D5": "2023-02-29",
      "D6": "yesterday",
      "D7": "1969-12-31T23:59:59Z",
    },
    preserve_empty_strings=true,
  )
  assert_eq(@Config.Config::port("PORT").load(p), Ok(8080))
  // Effect Config.Port is 1..65535: port 0 is rejected.
  assert_true(@Config.Config::port("ZERO").load(p) is Err(InvalidData(_, _)))
  assert_true(@Config.Config::port("BIG").load(p) is Err(InvalidData(_, _)))
  assert_true(@Config.Config::port("NEG").load(p) is Err(InvalidData(_, _)))
  assert_eq(@Config.Config::finite("F").load(p), Ok(1.5))
  assert_true(@Config.Config::finite("NAN").load(p) is Err(InvalidData(_, _)))
  assert_eq(@Config.Config::log_level("LVL").load(p), Ok("Warn"))
  assert_true(
    @Config.Config::log_level("BADLVL").load(p) is Err(InvalidData(_, _)),
  )
  assert_eq(@Config.Config::non_empty_string("LVL").load(p), Ok("Warn"))
  assert_true(
    @Config.Config::non_empty_string("E").load(p) is Err(InvalidData(_, _)),
  )
  assert_eq(@Config.Config::url("URL").load(p), Ok("https://example.com/a?b=1"))
  assert_eq(@Config.Config::url("MAIL").load(p), Ok("mailto:a@b.c"))
  for bad in ["NOURL", "SPACEURL", "EMPTYURL"] {
    assert_true(@Config.Config::url(bad).load(p) is Err(InvalidData(_, _)))
  }
  assert_eq(@Config.Config::date("D1").load(p), Ok(1705276800000L))
  assert_eq(@Config.Config::date("D2").load(p), Ok(1705314600000L))
  assert_eq(@Config.Config::date("D3").load(p), Ok(1705307400250L))
  assert_eq(@Config.Config::date("D4").load(p), Ok(0L))
  assert_eq(@Config.Config::date("D7").load(p), Ok(-1000L))
  // JavaScript rolls 2023-02-29 over to 2023-03-01, as Effect Config.Date does.
  assert_eq(@Config.Config::date("D5").load(p), Ok(1677628800000L))
  assert_true(@Config.Config::date("D6").load(p) is Err(InvalidData(_, _)))
  assert_true(@Config.Config::date("MISSING").load(p) is Err(Missing(_, _)))
}
