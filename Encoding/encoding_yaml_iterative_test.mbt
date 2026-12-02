// Tests for the iterative YAML parser: the alias-expansion budget ("billion
// laughs"), nesting far beyond the default max_depth without exhausting the
// stack, compact nested sequences, and multi-line quoted scalars.

///|
/// `levels` anchors, each a flow sequence of `width` aliases of the
/// previous one: the last describes width^levels scalars.
fn yaml_laughs(levels : Int32, width : Int32) -> String {
  let sb = StringBuilder()
  sb.write_string("l0: &l0 \"lol\"\n")
  for i in 1..<=levels {
    sb.write_string("l\{i}: &l\{i} [")
    for j in 0..<width {
      if j > 0 {
        sb.write_string(", ")
      }
      sb.write_string("*l\{i - 1}")
    }
    sb.write_string("]\n")
  }
  sb.to_string()
}

///|
fn yaml_iter_error(f : () -> Unit raise) -> String {
  try {
    f()
    ""
  } catch {
    e => e.to_string()
  }
}

///|
fn yaml_repeat(s : String, n : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<n {
    sb.write_string(s)
  }
  sb.to_string()
}

///|
/// Depth of a chain of single-element arrays or single-key objects, walked
/// with a loop.
fn yaml_chain_depth(value : Json) -> Int32 {
  let mut cur = value
  let mut depth = 0
  while true {
    match cur {
      Array(items) if items.length() == 1 => {
        depth += 1
        cur = items[0]
      }
      Object(map) if map.length() == 1 => {
        depth += 1
        let mut next = Json::null()
        for _, v in map {
          next = v
        }
        cur = next
      }
      _ => break
    }
  }
  depth
}

///|
test "Yaml alias budget: the classic billion laughs fails fast" {
  let doc = yaml_laughs(9, 10)
  let err = yaml_iter_error(fn() raise { @Encoding.Yaml::parse(doc) |> ignore })
  assert_true(err.contains("max_alias_expansion"), msg=err)
  assert_true(err.contains("1000000"), msg=err)
  // parse_all applies the budget to each document.
  let err_all = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse_all("a: 1\n---\n" + doc) |> ignore
  })
  assert_true(err_all.contains("max_alias_expansion"), msg=err_all)
}

///|
test "Yaml alias budget: expanded sizes are counted exactly" {
  // *x is a sequence plus three scalars: 4 nodes per reference.
  let flow = "a: &x [1, 2, 3]\nb: *x\nc: *x\n"
  let v = @Encoding.Yaml::parse(flow, max_alias_expansion=8)
  assert_eq(v, Json::object({ "a": [1, 2, 3], "b": [1, 2, 3], "c": [1, 2, 3] }))
  let err = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse(flow, max_alias_expansion=7) |> ignore
  })
  assert_true(err.contains("more than 7 nodes"), msg=err)
  assert_true(err.contains("line 3"), msg=err)
  // A block node anchored on its key line: a mapping, a scalar, and a
  // sequence of two scalars is 5 nodes.
  let block = "a: &x\n  k: 1\n  j: [1, 2]\nb: *x\n"
  assert_true(@Encoding.Yaml::parse(block, max_alias_expansion=5) is Object(_))
  let err2 = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse(block, max_alias_expansion=4) |> ignore
  })
  assert_true(err2.contains("more than 4 nodes"), msg=err2)
  // Aliases of aliases count their full expansion: l2 holds 2 * 3 + 3 nodes.
  let nested = yaml_laughs(2, 3)
  // l1 = 3 aliases of l0 (3 nodes), l2 = 3 aliases of l1 (4 nodes each).
  assert_true(
    @Encoding.Yaml::parse(nested, max_alias_expansion=15) is Object(_),
  )
  let err3 = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse(nested, max_alias_expansion=14) |> ignore
  })
  assert_true(err3.contains("more than 14 nodes"), msg=err3)
  // No aliases at all: a zero budget still parses.
  assert_true(
    @Encoding.Yaml::parse("a: &x 1\nb: [1, 2]\n", max_alias_expansion=0)
    is Object(_),
  )
}

///|
test "Yaml alias budget: a negative budget disables the check" {
  let doc = yaml_laughs(4, 10)
  let err = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse(doc, max_alias_expansion=100) |> ignore
  })
  assert_true(err.contains("max_alias_expansion"), msg=err)
  // 10^4 expanded scalars stays under the default budget.
  guard @Encoding.Yaml::parse(doc) is Object(m) else { fail("expected a map") }
  guard m.get("l4") is Some(Array(l4)) else { fail("expected l4") }
  assert_eq(l4.length(), 10)
  guard @Encoding.Yaml::parse(doc, max_alias_expansion=-1) is Object(m2) else {
    fail("expected a map")
  }
  assert_eq(m2.length(), 5)
}

///|
test "Yaml iterative: 100k-deep input fails at the default max_depth" {
  let n = 100_000
  let flow = yaml_repeat("[", n) + "1" + yaml_repeat("]", n)
  let err = yaml_iter_error(fn() raise { @Encoding.Yaml::parse(flow) |> ignore })
  assert_true(err.contains("Maximum YAML nesting depth of 1000"), msg=err)
  let dashes = yaml_repeat("- ", n) + "x"
  let err2 = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse(dashes) |> ignore
  })
  assert_true(err2.contains("Maximum YAML nesting depth of 1000"), msg=err2)
  let flow_map = yaml_repeat("{a: ", n) + "1" + yaml_repeat("}", n)
  let err3 = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse(flow_map) |> ignore
  })
  assert_true(err3.contains("Maximum YAML nesting depth of 1000"), msg=err3)
}

///|
test "Yaml iterative: 100k-deep flow input parses with a raised max_depth" {
  let n = 100_000
  let flow = yaml_repeat("[", n) + "1" + yaml_repeat("]", n)
  let v = @Encoding.Yaml::parse(flow, max_depth=200_000)
  assert_eq(yaml_chain_depth(v), n)
  let flow_map = yaml_repeat("{a: ", n) + "1" + yaml_repeat("}", n)
  let m = @Encoding.Yaml::parse(flow_map, max_depth=200_000)
  assert_eq(yaml_chain_depth(m), n)
}

///|
test "Yaml iterative: deep block nesting parses with a raised max_depth" {
  // Block mappings, one more space of indentation per level.
  let levels = 2000
  let sb = StringBuilder()
  for i in 0..<levels {
    sb.write_string(yaml_repeat(" ", i))
    sb.write_string("k:\n")
  }
  sb.write_string(yaml_repeat(" ", levels))
  sb.write_string("leaf\n")
  let doc = sb.to_string()
  let err = yaml_iter_error(fn() raise { @Encoding.Yaml::parse(doc) |> ignore })
  assert_true(err.contains("Maximum YAML nesting depth of 1000"), msg=err)
  let v = @Encoding.Yaml::parse(doc, max_depth=levels + 1)
  assert_eq(yaml_chain_depth(v), levels)
  let err2 = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse(doc, max_depth=levels) |> ignore
  })
  assert_true(err2.contains("nesting depth of 2000"), msg=err2)
  // Compact nested sequences on one line.
  let dashes = yaml_repeat("- ", 5000) + "x"
  let s = @Encoding.Yaml::parse(dashes, max_depth=5000)
  assert_eq(yaml_chain_depth(s), 5000)
  let err3 = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse(dashes, max_depth=4999) |> ignore
  })
  assert_true(err3.contains("nesting depth of 4999"), msg=err3)
}

///|
test "Yaml: compact nested sequences use the nested dash's column" {
  assert_eq(
    @Encoding.Yaml::parse("- - a\n  - b\n"),
    Json::array([Json::array(["a", "b"])]),
  )
  assert_eq(
    @Encoding.Yaml::parse("-   - a\n    - b\n- c\n"),
    Json::array([Json::array(["a", "b"]), "c"]),
  )
  // A mapping line after a compact nested sequence is mis-indented content,
  // not silently dropped (Effect also rejects it).
  let err = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse("- - a\n  b: 1\n") |> ignore
  })
  assert_true(err.contains("line 2"), msg=err)
}

///|
test "Yaml: multi-line quoted scalars fold like Effect" {
  // Expected values recorded from Effect 4.1.7's Yaml.parse.
  let cases : Array[(String, Json)] = [
    ("multi: \"a\n  b\"\n", Json::object({ "multi": "a b" })),
    ("k: \"a\n\n  b\n\n\n  c\"", Json::object({ "k": "a\nb\n\nc" })),
    ("k: \"a\\\n   b\"", Json::object({ "k": "ab" })),
    ("k: \"a  \n   b  \"", Json::object({ "k": "a b  " })),
    ("k: 'a\n  b''c\n\n  d'", Json::object({ "k": "a b'c\nd" })),
    ("- \"x\n  y\"\n- z", Json::array(["x y", "z"])),
    ("\"top\n line\"", Json::string("top line")),
    ("\"top\nline\"", Json::string("top line")),
    ("k: \"a\n  b\" # c\nz: 1", Json::object({ "k": "a b", "z": 1 })),
    ("k: \"a # x\n  b\"", Json::object({ "k": "a # x b" })),
    ("k: \"a\\tb\n  \\tc\"", Json::object({ "k": "a\tb \tc" })),
    ("- 'p\n  q'\n", Json::array(["p q"])),
    ("k: &q \"a\n  b\"\nj: *q\n", Json::object({ "k": "a b", "j": "a b" })),
  ]
  for c in cases {
    assert_eq(@Encoding.Yaml::parse(c.0), c.1, msg=c.0)
  }
  let bad_indent = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse("k: \"a\nb\"") |> ignore
  })
  assert_true(
    bad_indent.contains("Invalid quoted scalar indentation"),
    msg=bad_indent,
  )
  let bad_seq = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse("- \"x\ny\"") |> ignore
  })
  assert_true(
    bad_seq.contains("Invalid quoted scalar indentation"),
    msg=bad_seq,
  )
  let unterminated = yaml_iter_error(fn() raise {
    @Encoding.Yaml::parse("k: \"a\n  b") |> ignore
  })
  assert_true(
    unterminated.contains("Unterminated quoted YAML scalar"),
    msg=unterminated,
  )
}
