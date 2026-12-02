///|
fn iterative_nested_arrays(depth : Int32) -> String {
  let buf = StringBuilder()
  for _ in 0..<depth {
    buf.write_char('[')
  }
  for _ in 0..<depth {
    buf.write_char(']')
  }
  buf.to_string()
}

///|
/// Depth of a chain of single-element (innermost empty) arrays, walked with a
/// loop so that checking a very deep value does not recurse.
fn iterative_array_chain_depth(value : Json) -> Int32 {
  let mut cur = value
  let mut depth = 0
  while true {
    match cur {
      Array(items) => {
        depth += 1
        if items.is_empty() {
          break
        }
        assert_eq(items.length(), 1) catch {
          _ => return -1
        }
        cur = items[0]
      }
      _ => return -1
    }
  }
  depth
}

///|
/// The decode error raised by `f`, or a failing assertion if it succeeds.
fn iterative_decode_error(
  f : () -> Json raise @Encoding.EncodingError,
) -> (String, String, Int32?) raise {
  try f() catch {
    @Encoding.EncodingError(kind=Decode, module_name~, message~, offset~) =>
      (module_name, message, offset)
    err => fail("unexpected error: \{err}")
  } noraise {
    _ => fail("expected a decode error")
  }
}

///|
test "Iterative parsers: TOML 100_000-deep array hits the default max_depth" {
  let depth = 100_000
  let doc = "a = " + iterative_nested_arrays(depth)
  let max = @Encoding.ENCODING_DEFAULT_MAX_DEPTH
  let (module_name, message, offset) = iterative_decode_error(fn() raise @Encoding.EncodingError {
    @Encoding.Toml::parse(doc)
  })
  assert_eq(module_name, "Toml")
  assert_eq(message, "Maximum TOML nesting depth of \{max} exceeded")
  assert_eq(offset, Some(4 + max))
}

///|
test "Iterative parsers: JSON5 100_000-deep array hits the default max_depth" {
  let depth = 100_000
  let doc = iterative_nested_arrays(depth)
  let max = @Encoding.ENCODING_DEFAULT_MAX_DEPTH
  let (module_name, message, offset) = iterative_decode_error(fn() raise @Encoding.EncodingError {
    @Encoding.Json5::parse(doc)
  })
  assert_eq(module_name, "Json5")
  assert_eq(message, "Maximum JSON5 nesting depth of \{max} exceeded")
  assert_eq(offset, Some(max))
}

///|
test "Iterative parsers: TOML parses a 100_000-deep array without overflow" {
  let depth = 100_000
  let doc = "a = " + iterative_nested_arrays(depth)
  let value = @Encoding.Toml::parse(doc, max_depth=200_000)
  guard value is Object(table) && table.length() == 1 else {
    fail("expected a one-key table")
  }
  guard table.get("a") is Some(a) else { fail("missing key 'a'") }
  assert_eq(iterative_array_chain_depth(a), depth)
}

///|
test "Iterative parsers: JSON5 parses a 100_000-deep array without overflow" {
  let depth = 100_000
  let value = @Encoding.Json5::parse(
    iterative_nested_arrays(depth),
    max_depth=200_000,
  )
  assert_eq(iterative_array_chain_depth(value), depth)
}

///|
test "Iterative parsers: TOML deep inline tables and arrays without overflow" {
  // a = {k = [{k = [ ... {} ... ]}]}: 2 * 25_000 containers deep.
  let pairs = 25_000
  let buf = StringBuilder()
  buf.write_string("a = ")
  for _ in 0..<pairs {
    buf.write_string("{k = [")
  }
  buf.write_string("{}")
  for _ in 0..<pairs {
    buf.write_string("]}")
  }
  let value = @Encoding.Toml::parse(buf.to_string(), max_depth=2 * pairs + 1)
  guard value is Object(root) && root.get("a") is Some(a) else {
    fail("missing key 'a'")
  }
  let mut cur = a
  for _ in 0..<pairs {
    guard cur is Object(t) &&
      t.length() == 1 &&
      t.get("k") is Some(Array(items)) &&
      items.length() == 1 else {
      fail("unexpected shape")
    }
    cur = items[0]
  }
  guard cur is Object(last) && last.is_empty() else {
    fail("expected an empty innermost table")
  }
  // One level fewer allowed: the innermost `{}` exceeds the limit.
  let (_, message, _) = iterative_decode_error(fn() raise @Encoding.EncodingError {
    @Encoding.Toml::parse(buf.to_string(), max_depth=2 * pairs)
  })
  assert_eq(message, "Maximum TOML nesting depth of \{2 * pairs} exceeded")
}

///|
test "Iterative parsers: JSON5 deep objects and arrays without overflow" {
  // {k: [{k: [ ... {} ... ]}]}: 2 * 25_000 + 1 containers deep.
  let pairs = 25_000
  let buf = StringBuilder()
  for _ in 0..<pairs {
    buf.write_string("{k: [")
  }
  buf.write_string("{}")
  for _ in 0..<pairs {
    buf.write_string("]}")
  }
  let value = @Encoding.Json5::parse(buf.to_string(), max_depth=2 * pairs + 1)
  let mut cur = value
  for _ in 0..<pairs {
    guard cur is Object(t) &&
      t.length() == 1 &&
      t.get("k") is Some(Array(items)) &&
      items.length() == 1 else {
      fail("unexpected shape")
    }
    cur = items[0]
  }
  guard cur is Object(last) && last.is_empty() else {
    fail("expected an empty innermost object")
  }
  let (_, message, _) = iterative_decode_error(fn() raise @Encoding.EncodingError {
    @Encoding.Json5::parse(buf.to_string(), max_depth=2 * pairs)
  })
  assert_eq(message, "Maximum JSON5 nesting depth of \{2 * pairs} exceeded")
}

///|
test "Iterative parsers: TOML max_depth boundaries" {
  for max in [1, 2, 5, 37] {
    // Exactly max_depth arrays parse.
    let ok = @Encoding.Toml::parse(
      "a = " + iterative_nested_arrays(max),
      max_depth=max,
    )
    guard ok is Object(t) && t.get("a") is Some(a) else { fail("missing 'a'") }
    assert_eq(iterative_array_chain_depth(a), max)
    // One more fails at the opener that crosses the limit.
    let (module_name, message, offset) = iterative_decode_error(fn() raise @Encoding.EncodingError {
      @Encoding.Toml::parse(
        "a = " + iterative_nested_arrays(max + 1),
        max_depth=max,
      )
    })
    assert_eq(module_name, "Toml")
    assert_eq(message, "Maximum TOML nesting depth of \{max} exceeded")
    assert_eq(offset, Some(4 + max))
  }
  // Inline tables count towards the same limit as arrays.
  json_inspect(@Encoding.Toml::parse("a = {b = [{c = 1}]}", max_depth=3), content={
    "a": { "b": [{ "c": 1 }] },
  })
  let (_, message, offset) = iterative_decode_error(fn() raise @Encoding.EncodingError {
    @Encoding.Toml::parse("a = {b = [{c = 1}]}", max_depth=2)
  })
  assert_eq(message, "Maximum TOML nesting depth of 2 exceeded")
  assert_eq(offset, Some(10))
  // max_depth = 0 rejects any container but still parses scalars.
  json_inspect(@Encoding.Toml::parse("a = 1", max_depth=0), content={ "a": 1 })
  let (_, message, offset) = iterative_decode_error(fn() raise @Encoding.EncodingError {
    @Encoding.Toml::parse("a = {}", max_depth=0)
  })
  assert_eq(message, "Maximum TOML nesting depth of 0 exceeded")
  assert_eq(offset, Some(4))
}

///|
test "Iterative parsers: JSON5 max_depth boundaries" {
  for max in [1, 2, 5, 37] {
    let ok = @Encoding.Json5::parse(iterative_nested_arrays(max), max_depth=max)
    assert_eq(iterative_array_chain_depth(ok), max)
    let (module_name, message, offset) = iterative_decode_error(fn() raise @Encoding.EncodingError {
      @Encoding.Json5::parse(iterative_nested_arrays(max + 1), max_depth=max)
    })
    assert_eq(module_name, "Json5")
    assert_eq(message, "Maximum JSON5 nesting depth of \{max} exceeded")
    assert_eq(offset, Some(max))
  }
  json_inspect(@Encoding.Json5::parse("{a: [{b: 1}]}", max_depth=3), content={
    "a": [{ "b": 1 }],
  })
  let (_, message, offset) = iterative_decode_error(fn() raise @Encoding.EncodingError {
    @Encoding.Json5::parse("{a: [{b: 1}]}", max_depth=2)
  })
  assert_eq(message, "Maximum JSON5 nesting depth of 2 exceeded")
  assert_eq(offset, Some(5))
  json_inspect(@Encoding.Json5::parse("7", max_depth=0), content=7)
  let (_, message, offset) = iterative_decode_error(fn() raise @Encoding.EncodingError {
    @Encoding.Json5::parse(" []", max_depth=0)
  })
  assert_eq(message, "Maximum JSON5 nesting depth of 0 exceeded")
  assert_eq(offset, Some(1))
  // Sibling containers do not accumulate depth.
  let siblings = @Encoding.Json5::parse("[[], [[]], {}, {a: []}]", max_depth=3)
  json_inspect(siblings, content=[[], [[]], {}, { "a": [] }])
}

///|
test "Iterative parsers: TOML mixed nesting" {
  let doc =
    #|a = [{x = [1, {y = [2, 3], z.w = "s"}]}, [], {}, [[{}], [true]]]
    #|b = { p = { q = [ { r = 1.5 } ] }, s.t.u = [ [ 'lit' ] ] }
    #|c = [
    #|  { d = 1 }, # comment
    #|  [ { e = [ ] } ],
    #|]
  json_inspect(@Encoding.Toml::parse(doc), content={
    "a": [
      { "x": [1, { "y": [2, 3], "z": { "w": "s" } }] },
      [],
      {},
      [[{}], [true]],
    ],
    "b": { "p": { "q": [{ "r": 1.5 }] }, "s": { "t": { "u": [["lit"]] } } },
    "c": [{ "d": 1 }, [{ "e": [] }]],
  })
}

///|
test "Iterative parsers: JSON5 mixed nesting" {
  let doc =
    #|// comment
    #|{
    #|  a: [{b: [1, {c: 'x', d: [[], {}]}]}, [], {},],
    #|  "e": {f: {g: [ /* c */ {h: null}, [Infinity]]}},
    #|  i: [[[{j: [true, false,]}]]],
    #|}
  let v = @Encoding.Json5::parse(doc)
  guard v is Object(root) &&
    root.get("e") is Some(Object(e)) &&
    e.get("f") is Some(Object(f)) &&
    f.get("g") is Some(Array(g)) &&
    g[1] is Array(inf) &&
    inf[0] is Number(n, ..) else {
    fail("unexpected shape")
  }
  assert_true(n.is_inf() && n > 0.0)
  root.set("e", Json::null())
  json_inspect(Json::object(root), content={
    "a": [{ "b": [1, { "c": "x", "d": [[], {}] }] }, [], {}],
    "e": null,
    "i": [[[{ "j": [true, false] }]]],
  })
}

///|
test "Iterative parsers: errors inside nested containers keep their offsets" {
  let toml_cases : Array[(String, String, Int32)] = [
    ("a = [[1, 2], [3 4]]", "Expected ',' or ']' in TOML array", 16),
    ("a = [[1, [2]", "Unterminated TOML array", 12),
    ("a = {b = [{c = 1, c = 2}]}", "Duplicate TOML key 'c'", 23),
    ("a = {b = {c = 1}, b.d = 2}", "Cannot extend inline table 'b'", 25),
    (
      "a = [{b = 1,}]", "Trailing comma is not allowed in a TOML inline table", 12,
    ),
    ("a = [{b = 1 c = 2}]", "Expected ',' or '}' in TOML inline table", 12),
    ("a = [{b 1}]", "Expected '=' in TOML inline table", 8),
    ("a = [{b = ]", "Expected TOML value", 10),
  ]
  for case in toml_cases {
    let (doc, msg, off) = case
    let (_, message, offset) = iterative_decode_error(fn() raise @Encoding.EncodingError {
      @Encoding.Toml::parse(doc)
    })
    assert_eq((message, offset), (msg, Some(off)), msg=doc)
  }
  let json5_cases : Array[(String, String, Int32)] = [
    ("[[1, 2], [3 4]]", "Expected ',' or ']' in JSON5 array", 12),
    ("[[1, [2]", "Unterminated JSON5 array", 8),
    ("{a: [{b 1}]}", "Expected ':' after object key 'b'", 8),
    ("{a: [{b: 1 c: 2}]}", "Expected ',' or '}' in JSON5 object", 11),
    ("{a: [{b: 1,", "Unterminated JSON5 object", 11),
    ("[{a: [}]", "Unexpected character '}' in JSON5 value", 6),
    ("[[[", "Unterminated JSON5 array", 3),
    ("[[", "Unterminated JSON5 array", 2),
    ("{a: [", "Unterminated JSON5 array", 5),
    ("{a:", "Unexpected end of JSON5 input", 3),
  ]
  for case in json5_cases {
    let (doc, msg, off) = case
    let (_, message, offset) = iterative_decode_error(fn() raise @Encoding.EncodingError {
      @Encoding.Json5::parse(doc)
    })
    assert_eq((message, offset), (msg, Some(off)), msg=doc)
  }
}
