///|
fn yaml_rejects(doc : String) -> Bool {
  try {
    let _ = @Encoding.Yaml::parse(doc)
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, module_name="Yaml", ..) => true
    _ => false
  }
}

///|
test "Yaml: supported subset (mappings, sequences, flow, anchors, scalars)" {
  let doc =
    #|# config
    #|name: demo
    #|version: 1.5
    #|count: 42
    #|neg: -7
    #|hex: 0x1F
    #|enabled: true
    #|nothing: ~
    #|empty:
    #|quoted: "a\tb \u00e9 \x41 \U0001F600"
    #|single: 'it''s'
    #|apostrophe: it's here # trailing comment
    #|hash_in_value: a#b
    #|url: http://example.com:8080/x
    #|list:
    #|  - one
    #|  - two
    #|people:
    #|  - name: alice
    #|    age: 30
    #|  - name: bob
    #|flow: [1, "two", {k: v}]
    #|map: {a: 1, b: [x, y]}
    #|base: &base
    #|  x: 1
    #|  y: 2
    #|derived:
    #|  <<: *base
    #|  y: 3
    #|nested:
    #|  - - a
    #|    - b
    #|  - c
  let v = @Encoding.Yaml::parse(doc)
  assert_eq(jget(v, "name"), @json.Json::string("demo"))
  assert_eq(jget(v, "version"), @json.Json::number(1.5))
  assert_eq(jget(v, "count"), @json.Json::number(42.0))
  assert_eq(jget(v, "neg"), @json.Json::number(-7.0))
  assert_eq(jget(v, "hex"), @json.Json::number(31.0))
  assert_eq(jget(v, "enabled"), @json.Json::boolean(true))
  assert_eq(jget(v, "nothing"), @json.Json::null())
  assert_eq(jget(v, "empty"), @json.Json::null())
  assert_eq(jget(v, "quoted"), @json.Json::string("a\tb \u{e9} A \u{1F600}"))
  assert_eq(jget(v, "single"), @json.Json::string("it's"))
  assert_eq(jget(v, "apostrophe"), @json.Json::string("it's here"))
  assert_eq(jget(v, "hash_in_value"), @json.Json::string("a#b"))
  assert_eq(jget(v, "url"), @json.Json::string("http://example.com:8080/x"))
  assert_eq(jget(v, "list"), ["one", "two"])
  assert_eq(jget(v, "people"), [
    { "name": "alice", "age": 30 },
    { "name": "bob" },
  ])
  assert_eq(jget(v, "flow"), [1, "two", { "k": "v" }])
  assert_eq(jget(v, "map"), { "a": 1, "b": ["x", "y"] })
  assert_eq(jget(v, "derived"), { "x": 1, "y": 3 })
  assert_eq(jget(v, "nested"), [["a", "b"], "c"])
}

///|
test "Yaml: block scalars keep comments, markers and chomping exact" {
  assert_eq(
    jget(@Encoding.Yaml::parse("a: |\n  x\n  # y\n"), "a"),
    @json.Json::string("x\n# y\n"),
  )
  assert_eq(
    jget(@Encoding.Yaml::parse("a: |\n  x\n  ---\n  ...\nb: 1\n"), "a"),
    @json.Json::string("x\n---\n...\n"),
  )
  assert_eq(
    jget(@Encoding.Yaml::parse("a: |+\n  x\n"), "a"),
    @json.Json::string("x\n"),
  )
  assert_eq(
    jget(@Encoding.Yaml::parse("a: |+\n  x\n\n\nb: 1"), "a"),
    @json.Json::string("x\n\n\n"),
  )
  assert_eq(
    jget(@Encoding.Yaml::parse("a: |-\n  x\n  y\n\n"), "a"),
    @json.Json::string("x\ny"),
  )
  assert_eq(
    jget(@Encoding.Yaml::parse("a: |\n  x\n\n  y\n"), "a"),
    @json.Json::string("x\n\ny\n"),
  )
  assert_eq(
    jget(@Encoding.Yaml::parse("a: >\n a\n b\n\n c\n"), "a"),
    @json.Json::string("a b\nc\n"),
  )
  assert_eq(
    jget(@Encoding.Yaml::parse("a: >-\n a\n\n\n b"), "a"),
    @json.Json::string("a\n\nb"),
  )
  assert_eq(
    jget(@Encoding.Yaml::parse("a: >\n a\n   code\n b\n"), "a"),
    @json.Json::string("a\n  code\nb\n"),
  )
  assert_eq(
    jget(@Encoding.Yaml::parse("a: |\n    x\n    y\nb: 2"), "b"),
    @json.Json::number(2.0),
  )
  // A line indented less than the block but more than its parent is an error,
  // not silently truncated.
  assert_true(yaml_rejects("a: |\n    first\n  second"))
}

///|
test "Yaml: multi-line plain scalars fold; unparsed content is an error" {
  assert_eq(@Encoding.Yaml::parse("a: this is\n  continued\n\n  more\nb: 1"), {
    "a": "this is continued\nmore",
    "b": 1,
  })
  assert_eq(@Encoding.Yaml::parse("- foo\n  bar\n- baz"), ["foo bar", "baz"])
  for
    doc in [
      "- 1\nfoo: 2", "a: 1\n  b: 2", "a: \"\\q\"", "a: \"\\x4\"", "a: \"\\uD800\"",
      "a: 'unterminated", "a: [1, 2", "a: *missing",
    ] {
    assert_true(yaml_rejects(doc), msg=doc)
  }
  // A second document is an error (use `parse_all`); "..." ends the first.
  assert_true(yaml_rejects("---\na: 1\n---\nb: 2\n"))
  assert_true(yaml_rejects("a: 1\n...\ngarbage: ["))
  assert_eq(@Encoding.Yaml::parse("---\na: 1\n...\n"), { "a": 1 })
  assert_eq(@Encoding.Yaml::parse(""), @json.Json::null())
  assert_eq(@Encoding.Yaml::parse("# only a comment\n"), @json.Json::null())
}

///|
test "Yaml.parse: duplicate keys, colons in plain scalars and bad merges fail" {
  for
    doc in [
      "a: 1\na: 2\n", "a: b: c\n", "- a: 1\n  a: 2\n", "{a: 1, a: 2}", "x: &b 1\ny:\n  <<: *b\n",
      "b: &b {k: 1}\nm:\n  <<: *b\n  <<: *b\n",
    ] {
    assert_true(yaml_rejects(doc), msg=doc)
  }
  // A merged key may still be overridden by an explicit key, before or after.
  assert_eq(
    @Encoding.Yaml::parse("b: &b {k: 1, j: 2}\nm:\n  k: 0\n  <<: *b\n  j: 3\n"),
    { "b": { "k": 1, "j": 2 }, "m": { "k": 0, "j": 3 } },
  )
  // Colons without a following space stay plain text.
  assert_eq(@Encoding.Yaml::parse("u: http://x:80/a\nt: 12:30\n"), {
    "u": "http://x:80/a",
    "t": "12:30",
  })
  // Merges copying more than 100,000 keys in one document fail (Effect's
  // merge budget), bounding quadratic merge chains.
  let sb = StringBuilder()
  sb.write_string("b: &b {")
  for i in 0..<2000 {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string("k\{i}: \{i}")
  }
  sb.write_string("}\n")
  for i in 0..<60 {
    sb.write_string("m\{i}:\n  <<: *b\n")
  }
  let msg = try {
    ignore(@Encoding.Yaml::parse(sb.to_string()))
    ""
  } catch {
    e => e.to_string()
  }
  assert_true(msg.contains("merge keys copy more than 100000"), msg~)
}

///|
test "wave16: Yaml handles escaped doubled single quotes with # and : inside scalars and keys" {
  let v1 = @Encoding.Yaml::parse("msg: 'it''s # x'\n")
  assert_eq(jget(v1, "msg"), @json.Json::string("it's # x"))

  let v2 = @Encoding.Yaml::parse("'a''b: c': v\n")
  assert_eq(jget(v2, "a'b: c"), @json.Json::string("v"))

  let v3 = @Encoding.Yaml::parse(
    "'k''1: # not a comment': 'v''2: # also literal' # real comment\n",
  )
  assert_eq(
    jget(v3, "k'1: # not a comment"),
    @json.Json::string("v'2: # also literal"),
  )
}
