///|
test "Wave4 Config::unwrap decodes leaf and nested structured config descriptors" {
  let provider = @Config.ConfigProvider::from_map({
    "db.host": "127.0.0.1",
    "db.user": "admin",
    "app.name": "demo",
  })
  let leaf_cfg = @Config.Config::unwrap(
    @Config.ConfigWrap::Single(@Config.Config::string("name").nested("app")),
  )
  let leaf = leaf_cfg.load(provider).unwrap()
  assert_eq(leaf.as_leaf(), Some("demo"))
  assert_eq(leaf.get("any"), None)

  let nested_cfg = @Config.Config::unwrap(
    @Config.ConfigWrap::Group({
      "app": @Config.ConfigWrap::Single(
        @Config.Config::string("name").nested("app"),
      ),
      "db": @Config.ConfigWrap::Group({
        "host": @Config.ConfigWrap::Single(
          @Config.Config::string("host").nested("db"),
        ),
        "user": @Config.ConfigWrap::Single(
          @Config.Config::string("user").nested("db"),
        ),
      }),
    }),
  )
  let tree = nested_cfg.load(provider).unwrap()
  assert_eq(tree.as_leaf(), None)
  assert_eq(tree.get("app"), Some(@Config.ConfigTree::Leaf("demo")))
  let db = tree.get("db").unwrap()
  assert_eq(db.get("host"), Some(@Config.ConfigTree::Leaf("127.0.0.1")))
  assert_eq(db.get("user"), Some(@Config.ConfigTree::Leaf("admin")))
  assert_eq(db.get("missing"), None)
}

///|
test "Wave4 Config::unwrap accumulates failures across nested entries" {
  let provider = @Config.ConfigProvider::from_map({})
  let cfg = @Config.Config::unwrap(
    @Config.ConfigWrap::Group({
      "a": @Config.ConfigWrap::Single(@Config.Config::string("a")),
      "b": @Config.ConfigWrap::Single(@Config.Config::string("b")),
    }),
  )
  match cfg.load(provider) {
    Err(And(Missing(_, _), Missing(_, _))) => ()
    other =>
      fail(
        "expected accumulated And(Missing, Missing), got \{@debug.to_string(other)}",
      )
  }
}

///|
test "Wave4 ConfigProvider::{make_value, make_record, make_array} node constructors" {
  assert_eq(
    @Config.ConfigProvider::make_value("3000"),
    @Config.ConfigNode::Value("3000"),
  )
  assert_eq(
    @Config.ConfigProvider::make_record(["host", "port", "host"][:]),
    @Config.ConfigNode::Record(["host", "port"], None),
  )
  assert_eq(
    @Config.ConfigProvider::make_record(["a", "b"][:], value="inline"),
    @Config.ConfigNode::Record(["a", "b"], Some("inline")),
  )
  assert_eq(
    @Config.ConfigProvider::make_array(3),
    @Config.ConfigNode::List(3, None),
  )
  assert_eq(
    @Config.ConfigProvider::make_array(-5, value="fallback"),
    @Config.ConfigNode::List(0, Some("fallback")),
  )
}

///|
test "Wave4 ConfigProvider::make with make_value/make_record/make_array loads structured configs" {
  let provider = @Config.ConfigProvider::make(path => {
    match path {
      ["service"] =>
        Ok(
          Some(
            @Config.ConfigProvider::make_record(
              ["name", "ports", "name"][:],
              value="svc",
            ),
          ),
        )
      ["service", "name"] => Ok(Some(@Config.ConfigProvider::make_value("api")))
      ["service", "ports"] => Ok(Some(@Config.ConfigProvider::make_array(2)))
      ["service", "ports", "0"] =>
        Ok(Some(@Config.ConfigProvider::make_value("8080")))
      ["service", "ports", "1"] =>
        Ok(Some(@Config.ConfigProvider::make_value("8443")))
      _ => Ok(None)
    }
  })
  assert_eq(@Config.Config::string("service").load(provider), Ok("svc"))
  assert_eq(
    @Config.Config::string("name").nested("service").load(provider),
    Ok("api"),
  )
  assert_eq(
    @Config.Config::array_of("ports", @Config.Config::int(""))
    .nested("service")
    .load(provider),
    Ok([8080, 8443]),
  )
}
