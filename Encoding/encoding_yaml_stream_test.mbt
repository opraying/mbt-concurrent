///|
fn yaml_obj(pairs : Array[(String, Json)]) -> Json {
  Json::object(Map::from_array(pairs))
}

///|
test "Yaml.stringify: Effect doc example" {
  let value = yaml_obj([
    ("name", Json::string("effect")),
    ("ports", Json::array([Json::number(3000.0), Json::number(3001.0)])),
    ("version", Json::string("1")),
  ])
  assert_eq(
    @Encoding.Yaml::stringify(value),
    "name: effect\nports:\n  - 3000\n  - 3001\nversion: \"1\"\n",
  )
}

///|
test "Yaml.stringify_all: Effect doc example and empty stream" {
  assert_eq(
    @Encoding.Yaml::stringify_all([
      yaml_obj([("a", Json::number(1.0))]),
      Json::array([Json::string("b")]),
    ]),
    "a: 1\n---\n- b\n",
  )
  assert_eq(@Encoding.Yaml::stringify_all([]), "")
}

///|
test "Yaml.stringify: scalars, empties and quoting rules" {
  assert_eq(@Encoding.Yaml::stringify(Json::null()), "null\n")
  assert_eq(@Encoding.Yaml::stringify(Json::boolean(true)), "true\n")
  assert_eq(@Encoding.Yaml::stringify(Json::number(1.5)), "1.5\n")
  assert_eq(@Encoding.Yaml::stringify(Json::number(-0.0)), "-0.0\n")
  assert_eq(@Encoding.Yaml::stringify(Json::number(1.0 / 0.0)), ".inf\n")
  assert_eq(@Encoding.Yaml::stringify(Json::number(-1.0 / 0.0)), "-.inf\n")
  assert_eq(@Encoding.Yaml::stringify(Json::number(0.0 / 0.0)), ".nan\n")
  assert_eq(@Encoding.Yaml::stringify(Json::array([])), "[]\n")
  assert_eq(@Encoding.Yaml::stringify(yaml_obj([])), "{}\n")
  // Strings the core schema or YAML 1.1 readers take for non-strings are quoted.
  for
    s in [
      "true", "Null", "~", "1", "0x1F", "1_000", "yes", "Off", "y", "2024-01-01",
      ".inf", "-.inf", "+1", "1e3", "", " lead", "trail ", "a: b", "a #b", "- a",
      "---x", "...", "*ref", "&anchor", "!tag", "[x]", "{x}", "|", ">", "%x", "@x",
      "BACKTICKx", "a\tb", "a [b", "it 'q'",
    ] {
    let s = s.replace_all(old="BACKTICK", new="\u{60}")
    let out = @Encoding.Yaml::stringify(Json::string(s))
    assert_true(out.has_prefix("\""), msg="expected \{s} to be quoted: \{out}")
    assert_eq(@Encoding.Yaml::parse(out), Json::string(s))
  }
  // Ordinary text stays plain.
  for
    s in [
      "effect", "hello world", "it's", "a:b", "a#b", "caf\u{e9}", "-x", "1.2.3",
      "<<",
    ] {
    assert_eq(@Encoding.Yaml::stringify(Json::string(s)), s + "\n")
  }
}

///|
test "Yaml.stringify: escapes non-printables and keeps literal blocks" {
  assert_eq(
    @Encoding.Yaml::stringify(
      Json::string("a\u{0}b\u{7}\u{1b}\u{85}\u{2028}\u{feff}"),
    ),
    "\"a\\0b\\a\\e\\N\\L\\ufeff\"\n",
  )
  assert_eq(
    @Encoding.Yaml::stringify(
      yaml_obj([("text", Json::string("line 1\nline 2\n"))]),
    ),
    "text: |\n  line 1\n  line 2\n",
  )
  assert_eq(@Encoding.Yaml::stringify(Json::string("x\ny")), "|-\n  x\n  y\n")
  assert_eq(@Encoding.Yaml::stringify(Json::string("x\n\n")), "|+\n  x\n\n")
  // Leading whitespace on a line forbids a literal block.
  assert_eq(@Encoding.Yaml::stringify(Json::string(" x\ny")), "\" x\\ny\"\n")
  for
    s in [
      "line 1\nline 2\n", "x\ny", "x\n\n", "# not a comment\n--- not a marker", " x\ny",
    ] {
    assert_eq(
      @Encoding.Yaml::parse(@Encoding.Yaml::stringify(Json::string(s))),
      Json::string(s),
    )
  }
}

///|
test "Yaml.stringify: nested layout, indent option and merge-key quoting" {
  let value = yaml_obj([
    (
      "servers",
      Json::array([
        yaml_obj([
          ("host", Json::string("a")),
          ("ports", Json::array([Json::number(1.0)])),
        ]),
        Json::array([Json::number(2.0), Json::array([])]),
      ]),
    ),
    ("<<", yaml_obj([("x", Json::number(1.0))])),
    ("empty", yaml_obj([])),
  ])
  let two = @Encoding.Yaml::stringify(value)
  assert_eq(
    two,
    (
      #|servers:
      #|  - host: a
      #|    ports:
      #|      - 1
      #|  -
      #|    - 2
      #|    - []
      #|"<<":
      #|  x: 1
      #|empty: {}
      #|
    ),
  )
  // The quoted merge key is an ordinary key, so the value reads back unchanged.
  assert_eq(@Encoding.Yaml::parse(two), value)
  for indent in [1, 3, 4] {
    assert_eq(
      @Encoding.Yaml::parse(@Encoding.Yaml::stringify(value, indent~)),
      value,
    )
  }
  let err = try {
    ignore(@Encoding.Yaml::stringify(value, indent=0))
    None
  } catch {
    e => Some(e)
  }
  assert_eq(err.map(e => e.kind()), Some(@Encoding.EncodingErrorKind::Encode))
}

///|
test "Yaml.stringify: depth and key-length limits name the path" {
  let mut deep = Json::array([])
  for _ in 0..<1001 {
    deep = Json::array([deep])
  }
  let err = try {
    ignore(@Encoding.Yaml::stringify(yaml_obj([("a b", deep)])))
    ""
  } catch {
    e => e.message()
  }
  assert_true(err.contains("maximum nesting depth"), msg=err)
  assert_true(err.contains("at value[\"a b\"][0]"), msg=err)
  let long_key = String::make(1100, 'k')
  let err2 = try {
    ignore(
      @Encoding.Yaml::stringify_all([
        Json::null(),
        yaml_obj([(long_key, Json::null())]),
      ]),
    )
    ""
  } catch {
    e => e.message()
  }
  assert_true(err2.contains("implicit keys are limited to 1024"), msg=err2)
  assert_true(err2.contains("at value[1]"), msg=err2)
}

///|
test "Yaml.stringify: deepest printable value round-trips" {
  // ENCODING_DEFAULT_MAX_DEPTH (1000) nested collections, the parser's
  // default limit, print and read back; one more fails to print instead of
  // producing YAML that `parse` rejects.
  let mut deep = Json::number(1.0)
  let mut deep_map = Json::number(1.0)
  for _ in 0..<@Encoding.ENCODING_DEFAULT_MAX_DEPTH {
    deep = Json::array([deep])
    deep_map = yaml_obj([("k", deep_map)])
  }
  assert_eq(@Encoding.Yaml::parse(@Encoding.Yaml::stringify(deep)), deep)
  assert_eq(
    @Encoding.Yaml::parse(@Encoding.Yaml::stringify(deep_map)),
    deep_map,
  )
  let failed = try {
    ignore(@Encoding.Yaml::stringify(Json::array([deep])))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}

///|
test "Yaml.parse: a quoted merge key is an ordinary key" {
  assert_eq(
    @Encoding.Yaml::parse("base: &b {x: 1}\n\"<<\": *b\ny: 2\n"),
    yaml_obj([
      ("base", yaml_obj([("x", Json::number(1.0))])),
      ("<<", yaml_obj([("x", Json::number(1.0))])),
      ("y", Json::number(2.0)),
    ]),
  )
  assert_eq(
    @Encoding.Yaml::parse("- '<<': 1\n  b: 2\n"),
    Json::array([
      yaml_obj([("<<", Json::number(1.0)), ("b", Json::number(2.0))]),
    ]),
  )
  // The plain spelling still merges.
  assert_eq(
    @Encoding.Yaml::parse("base: &b {x: 1}\nm:\n  <<: *b\n  y: 2\n"),
    yaml_obj([
      ("base", yaml_obj([("x", Json::number(1.0))])),
      ("m", yaml_obj([("x", Json::number(1.0)), ("y", Json::number(2.0))])),
    ]),
  )
}

///|
test "Yaml.parse_all: Effect doc examples" {
  assert_eq(@Encoding.Yaml::parse_all("a: 1\n---\nb: 2\n"), [
    yaml_obj([("a", Json::number(1.0))]),
    yaml_obj([("b", Json::number(2.0))]),
  ])
  assert_eq(@Encoding.Yaml::parse_all(""), [])
  let failed = try {
    ignore(@Encoding.Yaml::parse_all("%YAML 1.1\n---\na: yes\n"))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}

///|
test "Yaml.parse_all: markers, empty documents and directives" {
  assert_eq(@Encoding.Yaml::parse_all("# only a comment\n\n"), [])
  assert_eq(@Encoding.Yaml::parse_all("---\n"), [Json::null()])
  assert_eq(@Encoding.Yaml::parse_all("---\n---\n"), [
    Json::null(),
    Json::null(),
  ])
  assert_eq(@Encoding.Yaml::parse_all("a\n...\nb\n"), [
    Json::string("a"),
    Json::string("b"),
  ])
  assert_eq(@Encoding.Yaml::parse_all("a\n...\n...\n"), [Json::string("a")])
  assert_eq(@Encoding.Yaml::parse_all("--- 1\n--- [1, 2]\n--- # c\nx: y\n"), [
    Json::number(1.0),
    Json::array([Json::number(1.0), Json::number(2.0)]),
    yaml_obj([("x", Json::string("y"))]),
  ])
  assert_eq(@Encoding.Yaml::parse_all("--- |\n  text\n---\n"), [
    Json::string("text\n"),
    Json::null(),
  ])
  assert_eq(@Encoding.Yaml::parse_all("%YAML 1.2\n---\na: 1\n"), [
    yaml_obj([("a", Json::number(1.0))]),
  ])
  // "---x" and "...x" are not markers.
  assert_eq(@Encoding.Yaml::parse_all("---x\n"), [Json::string("---x")])
  // A marker inside a block scalar is content when indented.
  assert_eq(@Encoding.Yaml::parse_all("k: |\n  ---\n  ...\n"), [
    yaml_obj([("k", Json::string("---\n...\n"))]),
  ])
  for
    bad in [
      "%TAG ! tag:x\n---\na\n", "%YAML 1.2\na: 1\n", "%YAML 1.2\n", "%YAML 1.2\n...\n",
      "%YAML 1.2\n%YAML 1.2\n---\n", "a\n... trailing\n", "a: [1\n---\nb\n",
    ] {
    let failed = try {
      ignore(@Encoding.Yaml::parse_all(bad))
      false
    } catch {
      e => {
        assert_eq(e.kind(), @Encoding.EncodingErrorKind::Decode)
        true
      }
    }
    assert_true(failed, msg="expected failure for \{bad}")
  }
}

///|
test "Yaml.parse_all: anchors are scoped to their document" {
  assert_eq(@Encoding.Yaml::parse_all("a: &x 1\nb: *x\n---\nc: 2\n"), [
    yaml_obj([("a", Json::number(1.0)), ("b", Json::number(1.0))]),
    yaml_obj([("c", Json::number(2.0))]),
  ])
  let failed = try {
    ignore(@Encoding.Yaml::parse_all("a: &x 1\n---\nb: *x\n"))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
}

///|
test "Yaml.parse vs parse_all: parse rejects a multi-document stream" {
  let input = "a: 1\n---\nb: 2\n"
  let err = try {
    ignore(@Encoding.Yaml::parse(input))
    ""
  } catch {
    e => e.message()
  }
  assert_true(err.contains("Expected a single YAML document"), msg=err)
  assert_true(err.contains("parse_all"), msg=err)
  assert_eq(@Encoding.Yaml::parse_all(input).length(), 2)
  // A trailing `---` starts a second (empty) document, as in Effect.
  assert_true(
    try {
      ignore(@Encoding.Yaml::parse("a: 1\n---\n"))
      false
    } catch {
      _ => true
    },
  )
  // A directive, `---` and `...` around one document are fine.
  assert_eq(
    @Encoding.Yaml::parse("%YAML 1.2\n---\na: 1\n...\n# trailing comment\n"),
    yaml_obj([("a", Json::number(1.0))]),
  )
}

///|
fn yaml_scalar_gen() -> @Testing.Gen[Json] {
  let tricky_char = @Testing.Gen::one_of(
    [
      'a', 'b', 'Z', ' ', ':', '#', '-', '\'', '"', '\n', '\t', '[', ']', '{', '}',
      '&', '*', '!', '|', '>', '%', '@', '\u{60}', ',', '?', '~', '0', '1', '.',
      'e', 'x', '\\', '\u{e9}', '\u{1F600}', '\u{85}', '\u{7f}', '\r', '\u{a0}',
    ][:],
  )
  @Testing.Gen::frequency(
    [
      (4, @Testing.Gen::string_of(tricky_char, max_len=12).map(Json::string)),
      (
        2,
        @Testing.Gen::one_of(
          [
            "true", "null", "yes", "1.5", "0x1F", "2024-01-01", "<<", "---", "...",
            "- a", "", " lead", "trail ", "a\n", "a\n\n", "\n", "x\n y\nz",
          ][:],
        ).map(Json::string),
      ),
      (
        2,
        @Testing.Gen::int_between(-100000, 100000).map(i => {
          Json::number(i.to_double())
        }),
      ),
      (
        1,
        @Testing.Gen::one_of([0.5, -2.25, 1.0e21, 1.0e-7, 1.0 / 0.0][:]).map(d => {
          Json::number(d)
        }),
      ),
      (
        1,
        @Testing.Gen::one_of(
          [Json::null(), Json::boolean(true), Json::boolean(false)][:],
        ),
      ),
    ][:],
  )
}

///|
fn yaml_json_gen(depth : Int32) -> @Testing.Gen[Json] {
  if depth == 0 {
    return yaml_scalar_gen()
  }
  let inner = yaml_json_gen(depth - 1)
  let key_gen = @Testing.Gen::frequency(
    [
      (
        3,
        @Testing.Gen::one_of(
          ["a", "b c", "<<", "1", "true", "k: v", "", "#x", "x\ny"][:],
        ),
      ),
      (1, yaml_scalar_gen().map(j => if j is String(s) { s } else { "n" })),
    ][:],
  )
  @Testing.Gen::frequency(
    [
      (2, yaml_scalar_gen()),
      (1, @Testing.Gen::array_of(inner, max_len=4).map(Json::array)),
      (
        1,
        @Testing.Gen::array_of(key_gen.zip(inner), max_len=4).map(pairs => {
          Json::object(Map::from_array(pairs))
        }),
      ),
    ][:],
  )
}

///|
test "Yaml: property parse(stringify(v)) == v" {
  let r = @Testing.check(
    @Testing.Gen::zip(yaml_json_gen(4), @Testing.Gen::int_between(1, 4)),
    fn(case_) {
      let (value, indent) = case_
      let text = @Encoding.Yaml::stringify(value, indent~) catch {
        _ => return false
      }
      let back = @Encoding.Yaml::parse(text) catch { _ => return false }
      back == value
    },
    runs=400,
    seed=7UL,
  )
  assert_true(r.is_passed(), msg=@debug.to_string(r.shrunk_counterexample()))
}

///|
test "Yaml: property parse_all(stringify_all(vs)) == vs" {
  let r = @Testing.check(
    @Testing.Gen::array_of(yaml_json_gen(3), max_len=4),
    fn(values) {
      let text = @Encoding.Yaml::stringify_all(values[:]) catch {
        _ => return false
      }
      let back = @Encoding.Yaml::parse_all(text) catch { _ => return false }
      back == values
    },
    runs=200,
    seed=11UL,
  )
  assert_true(r.is_passed(), msg=@debug.to_string(r.shrunk_counterexample()))
}
