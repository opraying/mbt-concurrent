///|
fn json_pointer_test_parse(pointer : String) -> @Data.JsonPointerError? {
  try @Data.JsonPointer::parse(pointer) catch {
    e => Some(e)
  } noraise {
    _ => None
  }
}

///|
fn json_pointer_test_doc() -> Json {
  {
    "foo": ["bar", "baz"],
    "": 0,
    "a/b": 1,
    "c%d": 2,
    "e^f": 3,
    "g|h": 4,
    "i\\j": 5,
    "k\"l": 6,
    " ": 7,
    "m~n": 8,
  }
}

///|
test "JsonPointer token escaping (RFC 6901 section 3/4)" {
  assert_eq(@Data.JsonPointer::escape_token("a/b"), "a~1b")
  assert_eq(@Data.JsonPointer::escape_token("c~d"), "c~0d")
  assert_eq(@Data.JsonPointer::escape_token("path/to~key"), "path~1to~0key")
  assert_eq(@Data.JsonPointer::escape_token(""), "")
  assert_eq(@Data.JsonPointer::escape_token("plain"), "plain")
  assert_eq(@Data.JsonPointer::escape_token("~1"), "~01")
  assert_eq(@Data.JsonPointer::unescape_token("a~1b"), "a/b")
  assert_eq(@Data.JsonPointer::unescape_token("c~0d"), "c~d")
  assert_eq(@Data.JsonPointer::unescape_token("path~1to~0key"), "path/to~key")
  // "~01" must decode to "~1", never to "/"
  assert_eq(@Data.JsonPointer::unescape_token("~01"), "~1")
  assert_eq(@Data.JsonPointer::unescape_token("~0~1~0"), "~/~")
  assert_eq(@Data.JsonPointer::unescape_token(""), "")
  // a dangling "~" is kept as is
  assert_eq(@Data.JsonPointer::unescape_token("a~"), "a~")
  assert_eq(@Data.JsonPointer::unescape_token("~2"), "~2")
}

///|
test "JsonPointer RFC 6901 section 5 examples resolve" {
  let doc = json_pointer_test_doc()
  let cases : Array[(String, Json)] = [
    ("", doc),
    ("/foo", ["bar", "baz"]),
    ("/foo/0", "bar"),
    ("/", 0),
    ("/a~1b", 1),
    ("/c%d", 2),
    ("/e^f", 3),
    ("/g|h", 4),
    ("/i\\j", 5),
    ("/k\"l", 6),
    ("/ ", 7),
    ("/m~0n", 8),
  ]
  for entry in cases {
    let (text, expected) = entry
    let pointer = @Data.JsonPointer::parse(text)
    assert_eq(pointer.get(doc), Some(expected))
    assert_true(pointer.has(doc))
    // format is the inverse of parse
    assert_eq(pointer.format(), text)
    assert_eq(pointer.to_string(), text)
  }
}

///|
test "JsonPointer RFC 6901 section 6 URI fragment examples" {
  let doc = json_pointer_test_doc()
  let cases : Array[(String, String)] = [
    ("#", ""),
    ("#/foo", "/foo"),
    ("#/foo/0", "/foo/0"),
    ("#/", "/"),
    ("#/a~1b", "/a~1b"),
    ("#/c%25d", "/c%d"),
    ("#/e%5Ef", "/e^f"),
    ("#/g%7Ch", "/g|h"),
    ("#/i%5Cj", "/i\\j"),
    ("#/k%22l", "/k\"l"),
    ("#/%20", "/ "),
    ("#/m~0n", "/m~0n"),
  ]
  for entry in cases {
    let (fragment, text) = entry
    let pointer = @Data.JsonPointer::parse(text)
    assert_eq(@Data.JsonPointer::parse_uri_fragment(fragment), Some(pointer))
    assert_eq(pointer.format_uri_fragment(), fragment)
    assert_true(pointer.get(doc) is Some(_))
  }
}

///|
test "JsonPointer parse errors and token structure" {
  assert_eq(
    json_pointer_test_parse("foo"),
    Some(@Data.JsonPointerError::MissingLeadingSlash("foo")),
  )
  assert_eq(
    json_pointer_test_parse("/a~2b"),
    Some(@Data.JsonPointerError::InvalidEscape("/a~2b")),
  )
  assert_eq(
    json_pointer_test_parse("/a~"),
    Some(@Data.JsonPointerError::InvalidEscape("/a~")),
  )
  assert_eq(
    @Data.JsonPointerError::MissingLeadingSlash("foo").to_string(),
    "Invalid JSON Pointer, it must start with \"/\": \"foo\"",
  )
  let root = @Data.JsonPointer::parse("")
  assert_true(root.is_root())
  assert_eq(root, @Data.JsonPointer::root())
  assert_eq(root.length(), 0)
  assert_eq(root.parent(), None)
  assert_eq(root.last(), None)
  // "/" is one empty token, "//" two, and a trailing slash adds an empty token
  assert_eq(@Data.JsonPointer::parse("/").tokens(), [""])
  assert_eq(@Data.JsonPointer::parse("//").tokens(), ["", ""])
  assert_eq(@Data.JsonPointer::parse("/a/").tokens(), ["a", ""])
  assert_eq(@Data.JsonPointer::parse("/a~1b/m~0n/~01").tokens(), [
    "a/b", "m~n", "~1",
  ])
  let p = @Data.JsonPointer::from_tokens(["a/b", "m~n"])
  assert_eq(p.format(), "/a~1b/m~0n")
  assert_eq(p.length(), 2)
  assert_eq(p.last(), Some("m~n"))
  assert_eq(p.parent(), Some(@Data.JsonPointer::from_tokens(["a/b"])))
  assert_eq(p.append("x").format(), "/a~1b/m~0n/x")
  assert_eq(p.append_index(3).format(), "/a~1b/m~0n/3")
  assert_eq(
    p.concat(@Data.JsonPointer::parse("/x/y")).format(),
    "/a~1b/m~0n/x/y",
  )
  // append does not mutate the receiver; tokens() is a copy
  assert_eq(p.length(), 2)
  let copy = p.tokens()
  copy.push("zzz")
  assert_eq(p.length(), 2)
  assert_true(root.is_prefix_of(p))
  assert_true(p.is_prefix_of(p))
  assert_true(p.parent().unwrap().is_prefix_of(p))
  assert_false(p.is_prefix_of(p.parent().unwrap()))
  assert_false(@Data.JsonPointer::parse("/x").is_prefix_of(p))
  assert_eq(p.to_json(), Json::string("/a~1b/m~0n"))
}

///|
test "JsonPointer get: array indexes, '-', and missing locations" {
  let doc : Json = {
    "list": [10, 20, [30, { "k": null }]],
    "obj": { "0": "zero" },
  }
  let get = fn(text : String) -> Json? {
    @Data.JsonPointer::parse(text).get(doc) catch {
      _ => None
    }
  }
  assert_eq(get("/list/0"), Some(10))
  assert_eq(get("/list/2/0"), Some(30))
  assert_eq(get("/list/2/1/k"), Some(Json::null()))
  // numeric-looking tokens are plain keys on objects
  assert_eq(get("/obj/0"), Some("zero"))
  // out of bounds, "-" (past the end), leading zeros, signs, non-digits
  assert_eq(get("/list/3"), None)
  assert_eq(get("/list/-"), None)
  assert_eq(get("/list/01"), None)
  assert_eq(get("/list/+1"), None)
  assert_eq(get("/list/-1"), None)
  assert_eq(get("/list/1.0"), None)
  assert_eq(get("/list/"), None)
  assert_eq(get("/list/99999999999999999999"), None)
  // missing member, stepping into a scalar
  assert_eq(get("/nope"), None)
  assert_eq(get("/list/0/x"), None)
  assert_eq(get("/obj/0/0"), None)
  assert_false(@Data.JsonPointer::parse("/nope").has(doc))
}

///|
test "JsonPointer URI fragments: percent-encoding and rejection" {
  assert_eq(
    @Data.JsonPointer::from_tokens(["users", "a/b", "Rate%"]).format_uri_fragment(),
    "#/users/a~1b/Rate%25",
  )
  assert_eq(@Data.JsonPointer::root().format_uri_fragment(), "#")
  assert_eq(
    @Data.JsonPointer::parse_uri_fragment("#/users/a~1b").map(p => p.tokens()),
    Some(["users", "a/b"]),
  )
  // UTF-8 multi-byte sequences (2, 3 and 4 bytes) round trip
  assert_eq(
    @Data.JsonPointer::parse_uri_fragment("#/caf%C3%A9").map(p => p.tokens()),
    Some(["café"]),
  )
  for token in ["café", "日本語", "😀", "a#b", "a b", "x?y=z&w", "[]{}<>"] {
    let p = @Data.JsonPointer::from_tokens([token])
    let fragment = p.format_uri_fragment()
    assert_eq(@Data.JsonPointer::parse_uri_fragment(fragment), Some(p))
  }
  assert_eq(
    @Data.JsonPointer::from_tokens(["日", "😀", "a#b"]).format_uri_fragment(),
    "#/%E6%97%A5/%F0%9F%98%80/a%23b",
  )
  // the empty string and "#" are the root
  assert_eq(
    @Data.JsonPointer::parse_uri_fragment(""),
    Some(@Data.JsonPointer::root()),
  )
  assert_eq(
    @Data.JsonPointer::parse_uri_fragment("#"),
    Some(@Data.JsonPointer::root()),
  )
  // an encoded slash is still a separator once decoded (as in Effect)
  assert_eq(
    @Data.JsonPointer::parse_uri_fragment("#/a%2Fb").map(p => p.tokens()),
    Some(["a", "b"]),
  )
  // rejections: not a fragment, bare '%', raw '#', raw non-ASCII or space,
  // missing leading slash, bad pointer escape, malformed UTF-8
  for
    bad in [
      "/foo", "#/%", "#/a#b", "#/café", "#/a b", "#foo", "#/a~2", "#/a~", "#/%C3",
      "#/%C3%28", "#/%FF", "#/%C0%AF", "#/%ED%A0%80", "#/%zz", "#/%4",
    ] {
    assert_eq(@Data.JsonPointer::parse_uri_fragment(bad), None)
  }
}

///|
test "JsonPointer property: parse(format(tokens)) and URI fragment round trip" {
  let token_gen = @Testing.Gen::one_of(
    ["", "a", "~", "/", "~0", "~1", "a/b", "m~n", "0", "-", "é", "%", "#", " "][:],
  )
  let report = @Testing.check_result(
    token_gen.array_of(max_len=6),
    tokens => {
      let p = @Data.JsonPointer::from_tokens(tokens)
      let reparsed = @Data.JsonPointer::parse(p.format()) catch {
        e => return Err("parse failed: \{e}")
      }
      if reparsed != p {
        return Err("string round trip changed \{p.format()}")
      }
      if @Data.JsonPointer::parse_uri_fragment(p.format_uri_fragment()) !=
        Some(p) {
        return Err("fragment round trip changed \{p.format_uri_fragment()}")
      }
      for token in tokens {
        let escaped = @Data.JsonPointer::escape_token(token)
        if escaped.contains("/") ||
          @Data.JsonPointer::unescape_token(escaped) != token {
          return Err("token round trip failed for \{token}")
        }
      }
      Ok(())
    },
    runs=300,
    seed=6901UL,
  )
  assert_true(report.is_passed())
}
