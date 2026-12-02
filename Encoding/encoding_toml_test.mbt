///|
fn toml_rejects(doc : String) -> Bool {
  try {
    let _ = @Encoding.Toml::parse(doc)
    false
  } catch {
    @Encoding.EncodingError(kind=Decode, module_name="Toml", ..) => true
    _ => false
  }
}

///|
test "Toml: TOML 1.0 valid documents" {
  let doc =
    #|# comment
    #|title = "TOML \"Example\"" # trailing comment
    #|literal = 'C:\Users\x'
    #|multi = """
    #|Roses are red
    #|Violets are \
    #|    blue"""
    #|raw_multi = '''
    #|first
    #|  second'''
    #|esc = "tab\tnl\nu\u00e9U\U0001F600"
    #|quotes = """a""b"""""
    #|int = +99
    #|neg = -17
    #|under = 1_000_000
    #|hex = 0xDEAD_beef
    #|oct = 0o755
    #|bin = 0b1101
    #|flt = 6.626e-34
    #|flt2 = -0.01
    #|flt3 = 5e+22
    #|pinf = inf
    #|t = true
    #|odt = 1979-05-27T07:32:00Z
    #|odt2 = 1979-05-27 07:32:00.999999-07:00
    #|ldt = 1979-05-27T07:32:00
    #|ld = 1979-05-27
    #|lt = 00:32:00.5
    #|arr = [ 1, 2, 3, ]
    #|nested = [ [1, 2], ["a", 'b'], [ { x = 1 } ] ]
    #|multiline_arr = [
    #|  1, # one
    #|  2,
    #|]
    #|inline = { first = "Tom", last.name = "Preston-Werner" }
    #|"quoted key" = 1
    #|'literal key' = 2
    #|"" = 3
    #|a.b.c = 1
    #|a.b.d = 2
    #|
    #|[server]
    #|host = "localhost"
    #|
    #|[server.tls]
    #|enabled = true
    #|
    #|[x.y.z.w] # implicit super tables
    #|[x]       # defining a super-table afterwards is valid
    #|k = 1
    #|
    #|[[products]]
    #|name = "Hammer"
    #|
    #|[[products]]
    #|
    #|[[products]]
    #|name = "Nail"
    #|
    #|[[fruits]]
    #|name = "apple"
    #|[fruits.physical]
    #|color = "red"
    #|[[fruits.varieties]]
    #|name = "red delicious"
    #|[[fruits.varieties]]
    #|name = "granny smith"
    #|[[fruits]]
    #|name = "banana"
    #|[[fruits.varieties]]
    #|name = "plantain"
    #|
    #|[fruit]
    #|apple.color = "red"
    #|apple.taste.sweet = true
    #|[fruit.apple.texture]
    #|smooth = true
  let v = @Encoding.Toml::parse(doc)
  assert_eq(jget(v, "title"), @json.Json::string("TOML \"Example\""))
  assert_eq(jget(v, "literal"), @json.Json::string("C:\\Users\\x"))
  assert_eq(
    jget(v, "multi"),
    @json.Json::string("Roses are red\nViolets are blue"),
  )
  assert_eq(jget(v, "raw_multi"), @json.Json::string("first\n  second"))
  assert_eq(jget(v, "esc"), @json.Json::string("tab\tnl\nu\u{e9}U\u{1F600}"))
  assert_eq(jget(v, "quotes"), @json.Json::string("a\"\"b\"\""))
  assert_eq(jget(v, "int"), @json.Json::number(99.0))
  assert_eq(jget(v, "neg"), @json.Json::number(-17.0))
  assert_eq(jget(v, "under"), @json.Json::number(1000000.0))
  assert_eq(jget(v, "hex"), @json.Json::number(3735928559.0))
  assert_eq(jget(v, "oct"), @json.Json::number(493.0))
  assert_eq(jget(v, "bin"), @json.Json::number(13.0))
  assert_eq(jget(v, "flt2"), @json.Json::number(-0.01))
  assert_eq(jget(v, "flt3"), @json.Json::number(5.0e22))
  assert_eq(jget(v, "odt"), @json.Json::string("1979-05-27T07:32:00Z"))
  assert_eq(
    jget(v, "odt2"),
    @json.Json::string("1979-05-27 07:32:00.999999-07:00"),
  )
  assert_eq(jget(v, "ldt"), @json.Json::string("1979-05-27T07:32:00"))
  assert_eq(jget(v, "ld"), @json.Json::string("1979-05-27"))
  assert_eq(jget(v, "lt"), @json.Json::string("00:32:00.5"))
  assert_eq(jget(v, "arr"), [1, 2, 3])
  assert_eq(jget(v, "nested"), [[1, 2], ["a", "b"], [{ "x": 1 }]])
  assert_eq(jget(v, "multiline_arr"), [1, 2])
  assert_eq(jget(v, "inline"), {
    "first": "Tom",
    "last": { "name": "Preston-Werner" },
  })
  assert_eq(jget(v, "quoted key"), @json.Json::number(1.0))
  assert_eq(jget(v, "literal key"), @json.Json::number(2.0))
  assert_eq(jget(v, ""), @json.Json::number(3.0))
  assert_eq(jget(v, "a"), { "b": { "c": 1, "d": 2 } })
  assert_eq(jget(v, "server"), {
    "host": "localhost",
    "tls": { "enabled": true },
  })
  assert_eq(jget(v, "x"), { "y": { "z": { "w": {} } }, "k": 1 })
  assert_eq(jget(v, "products"), [{ "name": "Hammer" }, {}, { "name": "Nail" }])
  assert_eq(jget(v, "fruits"), [
    {
      "name": "apple",
      "physical": { "color": "red" },
      "varieties": [{ "name": "red delicious" }, { "name": "granny smith" }],
    },
    { "name": "banana", "varieties": [{ "name": "plantain" }] },
  ])
  assert_eq(jget(v, "fruit"), {
    "apple": {
      "color": "red",
      "taste": { "sweet": true },
      "texture": { "smooth": true },
    },
  })
  // CRLF line endings and a leading BOM.
  assert_eq(@Encoding.Toml::parse("\u{feff}a = 1\r\n[t]\r\nb = 2\r\n"), {
    "a": 1,
    "t": { "b": 2 },
  })
}

///|
test "Toml: invalid documents are rejected (TOML 1.0)" {
  let invalid = [
    // duplicate keys and table redefinition
    "a = 1\na = 2", "[a]\nx = 1\n[a]\ny = 2", "[a]\n[a]", "a = 1\n[a]", "a.b = 1\n[a.b]",
    "[fruit]\napple.color = 'red'\n[fruit.apple]", "[a.b.c]\nz = 9\n[a]\nb.c.t = 1",
    // inline tables and static arrays are immutable
     "a = {x = 1}\n[a]\ny = 2", "a = {x = 1}\na.y = 2", "a = [1]\n[[a]]", "a = [{x = 1}]\n[a.b]",
    "a = [{x = 1}]\na.b = 1", "a = {x = {y = 1}, x.z = 2}", "[[a]]\n[a]", "[a]\n[[a]]",
    // malformed numbers
     "a = 01", "a = -01", "a = 1__0", "a = _1", "a = 1_", "a = 1._5", "a = 1.", "a = .5",
    "a = 1e", "a = 0x", "a = 0x_1", "a = 0x1__2", "a = +0x10", "a = 0b102", "a = 0o8",
    "a = 1.e5", "a = 00.1",
    // malformed dates and times
     "a = 1979-13-01", "a = 1979-02-30", "a = 1979-05-27T25:00:00", "a = 1979-05-27T07:60:00",
    "a = 07:32", "a = 1979-05-27Z", "a = 1979-5-27",
    // malformed strings, keys and structure
     "a = \"unterminated", "a = 'x\ny'", "a = \"\\q\"", "a = \"\\uD800\"", "= 1",
    "a", "a = ", "a = 1 2", "[a", "[[a]", "a = [1, 2", "a = {x = 1", "a = {x = 1,}",
    "a = {\nx = 1}", "a.=1", "[a.]", "a = \"\"\"x\\  y\"\"\"", "a = \"x\u{01}y\"",
    "a = 'x\u{7f}y'",
  ]
  for doc in invalid {
    assert_true(toml_rejects(doc), msg=doc)
  }
}

///|
test "Toml: depth limit and large documents do not overflow the stack" {
  let deep = StringBuilder()
  deep.write_string("a = ")
  for _ in 0..<1001 {
    deep.write_char('[')
  }
  assert_true(toml_rejects(deep.to_string()))
  let keys = StringBuilder()
  keys.write_string("k")
  for _ in 0..<1001 {
    keys.write_string(".k")
  }
  keys.write_string(" = 1")
  assert_true(toml_rejects(keys.to_string()))
}

///|
test "Toml: integers beyond 2^53 keep their exact text" {
  let v = @Encoding.Toml::parse(
    "big = 9_007_199_254_740_993\nsmall = -9223372036854775808\n",
  )
  match jget(v, "big") {
    Number(_, repr~) => assert_eq(repr, Some("9007199254740993"))
    _ => fail("expected number")
  }
  assert_eq(jget(v, "big").stringify(), "9007199254740993")
  assert_eq(jget(v, "small").stringify(), "-9223372036854775808")
  // Multi-line strings keep tabs and newlines; a line-ending backslash with
  // trailing spaces still trims.
  let s = @Encoding.Toml::parse("s = \"\"\"a\tb\\   \n   c\"\"\"")
  assert_eq(jget(s, "s"), @json.Json::string("a\tbc"))
}
