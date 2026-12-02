///|
test "Ini: sections, dotted nesting, arrays, comments, flags, and scalars" {
  let doc =
    #|; global comment
    #|global = value
    #|debug = true
    #|empty = null
    #|flag_only
    #|
    #|[server]
    #|host = "127.0.0.1" # inline comment
    #|tags[] = alpha
    #|tags[] = beta
    #|
    #|[database.primary]
    #|name = 'main_db'
    #|
  let parsed = @Encoding.Ini::parse(doc)
  match parsed {
    Object(root) => {
      assert_eq(root.get("global"), Some(@json.Json::string("value")))
      assert_eq(root.get("debug"), Some(@json.Json::boolean(true)))
      assert_eq(root.get("empty"), Some(@json.Json::null()))
      assert_eq(root.get("flag_only"), Some(@json.Json::boolean(true)))
      match root.get("server") {
        Some(Object(srv)) => {
          assert_eq(srv.get("host"), Some(@json.Json::string("127.0.0.1")))
          assert_eq(
            srv.get("tags"),
            Some(
              @json.Json::array([
                @json.Json::string("alpha"),
                @json.Json::string("beta"),
              ]),
            ),
          )
        }
        other => fail("expected server object, got \{@debug.to_string(other)}")
      }
      match root.get("database") {
        Some(Object(db)) =>
          match db.get("primary") {
            Some(Object(p)) =>
              assert_eq(p.get("name"), Some(@json.Json::string("main_db")))
            other =>
              fail(
                "expected database.primary object, got \{@debug.to_string(other)}",
              )
          }
        other =>
          fail("expected database object, got \{@debug.to_string(other)}")
      }
    }
    other => fail("expected Ini object, got \{@debug.to_string(other)}")
  }
}

///|
test "Jsonc: line/block comments, strings with slashes, trailing commas, strict mode" {
  let raw =
    #|\u{feff}{
    #|  // line comment
    #|  "url": "https://example.com/*not-a-comment*/",
    #|  /* block
    #|     comment */
    #|  "ports": [80, 443,],
    #|}
  let parsed = @Encoding.Jsonc::parse(
    "\u{feff}{\n  // line comment\n  \"url\": \"https://example.com/*not-a-comment*/\",\n  /* block\n     comment */\n  \"ports\": [80, 443,],\n}",
    allow_trailing_commas=true,
  )
  ignore(raw)
  match parsed {
    Object(m) => {
      assert_eq(
        m.get("url"),
        Some(@json.Json::string("https://example.com/*not-a-comment*/")),
      )
      assert_eq(
        m.get("ports"),
        Some(
          @json.Json::array([
            @json.Json::number(80.0),
            @json.Json::number(443.0),
          ]),
        ),
      )
    }
    other => fail("expected Jsonc object, got \{@debug.to_string(other)}")
  }

  // Trailing comma rejected by default (as in Effect) and when
  // allow_trailing_commas=false
  assert_true(
    try {
      let _ = @Encoding.Jsonc::parse("{\"a\": 1,}")
      false
    } catch {
      @Encoding.EncodingError(kind=Decode, ..) => true
      _ => false
    },
  )
  let strict_err = try {
    let _ = @Encoding.Jsonc::parse("{\"a\": 1,}", allow_trailing_commas=false)
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(strict_err)

  // Unterminated block comment rejected
  let unterminated = try {
    let _ = @Encoding.Jsonc::parse("/* oops {\"a\":1}")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(unterminated)
}

///|
test "Json5: unquoted keys, single quotes, hex, leading/trailing dots, comments, trailing commas" {
  let doc =
    #|{
    #|  // unquoted identifier key
    #|  unquoted: 'single \'quoted\'',
    #|  hex: 0xDEAD,
    #|  leadDot: .5,
    #|  trailDot: 5.,
    #|  plus: +42,
    #|  /* block */
    #|  arr: [true, false, null, -0x10,],
    #|}
  let parsed = @Encoding.Json5::parse(doc)
  match parsed {
    Object(m) => {
      assert_eq(m.get("unquoted"), Some(@json.Json::string("single 'quoted'")))
      assert_eq(m.get("hex"), Some(@json.Json::number(57005.0)))
      assert_eq(m.get("leadDot"), Some(@json.Json::number(0.5)))
      assert_eq(m.get("trailDot"), Some(@json.Json::number(5.0)))
      assert_eq(m.get("plus"), Some(@json.Json::number(42.0)))
      assert_eq(
        m.get("arr"),
        Some(
          @json.Json::array([
            @json.Json::boolean(true),
            @json.Json::boolean(false),
            @json.Json::null(),
            @json.Json::number(-16.0),
          ]),
        ),
      )
    }
    other => fail("expected Json5 object, got \{@debug.to_string(other)}")
  }

  let bad = try {
    let _ = @Encoding.Json5::parse("{ port: }")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(bad)
}

///|
test "Toml: tables, array of tables, inline tables, strings, numbers, dates" {
  let doc =
    #|title = "TOML Example"
    #|hex_num = 0x1_0
    #|oct_num = 0o10
    #|bin_num = 0b1010
    #|pi = 3.14_15
    #|enabled = true
    #|created = 2026-04-01T12:30:00Z
    #|point = { x = 1, y = 2 }
    #|literal = 'C:\Users\name'
    #|multi = """
    #|hello
    #|world"""
    #|
    #|[server.http]
    #|ports = [80, 443,]
    #|
    #|[[products]]
    #|name = "Hammer"
    #|
    #|[[products]]
    #|name = "Nail"
    #|
  let parsed = @Encoding.Toml::parse(doc)
  match parsed {
    Object(m) => {
      assert_eq(m.get("title"), Some(@json.Json::string("TOML Example")))
      assert_eq(m.get("hex_num"), Some(@json.Json::number(16.0)))
      assert_eq(m.get("oct_num"), Some(@json.Json::number(8.0)))
      assert_eq(m.get("bin_num"), Some(@json.Json::number(10.0)))
      assert_eq(m.get("pi"), Some(@json.Json::number(3.1415)))
      assert_eq(m.get("enabled"), Some(@json.Json::boolean(true)))
      assert_eq(
        m.get("created"),
        Some(@json.Json::string("2026-04-01T12:30:00Z")),
      )
      assert_eq(m.get("literal"), Some(@json.Json::string("C:\\Users\\name")))
      assert_eq(m.get("multi"), Some(@json.Json::string("hello\nworld")))
      match m.get("products") {
        Some(Array(prods)) => {
          assert_eq(prods.length(), 2)
          match prods[1] {
            Object(p) =>
              assert_eq(p.get("name"), Some(@json.Json::string("Nail")))
            other =>
              fail("expected product object, got \{@debug.to_string(other)}")
          }
        }
        other => fail("expected products array, got \{@debug.to_string(other)}")
      }
    }
    other => fail("expected Toml object, got \{@debug.to_string(other)}")
  }

  // Duplicate key error
  let dup = try {
    let _ = @Encoding.Toml::parse("a = 1\na = 2\n")
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, ..) => true
    _ => false
  }
  assert_true(dup)
}

///|
test "Yaml: block mappings, sequences, flow collections, block scalars, anchors, merge" {
  let doc =
    #|---
    #|defaults: &base
    #|  retries: 3
    #|  enabled: true
    #|service:
    #|  <<: *base
    #|  name: "api-gateway"
    #|  ports: [8080, 8443]
    #|  tags:
    #|    - prod
    #|    - edge
    #|  notes: |-
    #|    first line
    #|    second line
    #|  items:
    #|    - id: 1
    #|      label: 'one''s'
    #|    - id: 2
    #|      label: two
    #|...
  let parsed = @Encoding.Yaml::parse(doc)
  match parsed {
    Object(root) =>
      match root.get("service") {
        Some(Object(svc)) => {
          assert_eq(svc.get("retries"), Some(@json.Json::number(3.0)))
          assert_eq(svc.get("enabled"), Some(@json.Json::boolean(true)))
          assert_eq(svc.get("name"), Some(@json.Json::string("api-gateway")))
          assert_eq(
            svc.get("ports"),
            Some(
              @json.Json::array([
                @json.Json::number(8080.0),
                @json.Json::number(8443.0),
              ]),
            ),
          )
          assert_eq(
            svc.get("tags"),
            Some(
              @json.Json::array([
                @json.Json::string("prod"),
                @json.Json::string("edge"),
              ]),
            ),
          )
          assert_eq(
            svc.get("notes"),
            Some(@json.Json::string("first line\nsecond line")),
          )
          match svc.get("items") {
            Some(Array(items)) => {
              assert_eq(items.length(), 2)
              match items[0] {
                Object(it) => {
                  assert_eq(it.get("id"), Some(@json.Json::number(1.0)))
                  assert_eq(it.get("label"), Some(@json.Json::string("one's")))
                }
                other =>
                  fail("expected item 0 object, got \{@debug.to_string(other)}")
              }
            }
            other =>
              fail("expected items array, got \{@debug.to_string(other)}")
          }
        }
        other => fail("expected service object, got \{@debug.to_string(other)}")
      }
    other => fail("expected Yaml object, got \{@debug.to_string(other)}")
  }
}

///|
test "Documents edge cases: Json5 Infinity/NaN, Toml dotted keys & multiline literal, Yaml folded & flow" {
  // Json5 Infinity, -Infinity, NaN, multiline string escape
  let j5 = @Encoding.Json5::parse(
    "{ a: Infinity, b: -Infinity, c: NaN, s: 'hello \\\nworld' }",
  )
  match j5 {
    Object(m) => {
      match m.get("a") {
        Some(Number(v, ..)) => assert_true(v.is_inf() && v > 0.0)
        _ => fail("expected +Infinity")
      }
      match m.get("b") {
        Some(Number(v, ..)) => assert_true(v.is_inf() && v < 0.0)
        _ => fail("expected -Infinity")
      }
      match m.get("c") {
        Some(Number(v, ..)) => assert_true(v.is_nan())
        _ => fail("expected NaN")
      }
      assert_eq(m.get("s"), Some(@json.Json::string("hello world")))
    }
    _ => fail("expected Json5 object")
  }

  // Toml dotted keys + multiline literal string + negative zero/inf
  let toml = @Encoding.Toml::parse(
    "a.b.c = 7\nraw = '''\nline1\n\\n stays raw'''\n",
  )
  match toml {
    Object(m) => {
      assert_eq(m.get("raw"), Some(@json.Json::string("line1\n\\n stays raw")))
      match m.get("a") {
        Some(Object(a)) =>
          match a.get("b") {
            Some(Object(b)) =>
              assert_eq(b.get("c"), Some(@json.Json::number(7.0)))
            _ => fail("expected a.b")
          }
        _ => fail("expected a")
      }
    }
    _ => fail("expected Toml object")
  }

  // Yaml folded scalar, multiline flow mapping, null/hex/octal scalars
  let yaml = @Encoding.Yaml::parse(
    "folded: >-\n  hello\n  world\nflow: {\n  a: 0x10,\n  b: null\n}\n",
  )
  match yaml {
    Object(m) => {
      assert_eq(m.get("folded"), Some(@json.Json::string("hello world")))
      match m.get("flow") {
        Some(Object(f)) => {
          assert_eq(f.get("a"), Some(@json.Json::number(16.0)))
          assert_eq(f.get("b"), Some(@json.Json::null()))
        }
        _ => fail("expected flow object")
      }
    }
    _ => fail("expected Yaml object")
  }
}
