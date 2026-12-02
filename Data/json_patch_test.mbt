///|
fn json_patch_test_error(
  ops : Array[@Data.JsonPatchOperation],
  doc : Json,
) -> @Data.JsonPatchError? {
  try @Data.JsonPatch::from_array(ops).apply(doc) catch {
    e => Some(e)
  } noraise {
    _ => None
  }
}

///|
fn json_patch_test_apply(
  ops : Array[@Data.JsonPatchOperation],
  doc : Json,
) -> Json raise @Data.JsonPatchError {
  @Data.JsonPatch::from_array(ops).apply(doc)
}

///|
test "JsonPatch RFC 6902 appendix A examples (A.1 - A.16)" {
  // A.1 adding an object member
  assert_eq(
    json_patch_test_apply([Add(path="/baz", value="qux")], { "foo": "bar" }),
    { "baz": "qux", "foo": "bar" },
  )
  // A.2 adding an array element
  assert_eq(
    json_patch_test_apply([Add(path="/foo/1", value="qux")], {
      "foo": ["bar", "baz"],
    }),
    { "foo": ["bar", "qux", "baz"] },
  )
  // A.3 removing an object member
  assert_eq(
    json_patch_test_apply([Remove(path="/baz")], { "baz": "qux", "foo": "bar" }),
    { "foo": "bar" },
  )
  // A.4 removing an array element
  assert_eq(
    json_patch_test_apply([Remove(path="/foo/1")], {
      "foo": ["bar", "qux", "baz"],
    }),
    { "foo": ["bar", "baz"] },
  )
  // A.5 replacing a value
  assert_eq(
    json_patch_test_apply([Replace(path="/baz", value="boo")], {
      "baz": "qux",
      "foo": "bar",
    }),
    { "baz": "boo", "foo": "bar" },
  )
  // A.6 moving a value
  assert_eq(
    json_patch_test_apply([Move(from="/foo/waldo", path="/qux/thud")], {
      "foo": { "bar": "baz", "waldo": "fred" },
      "qux": { "corge": "grault" },
    }),
    { "foo": { "bar": "baz" }, "qux": { "corge": "grault", "thud": "fred" } },
  )
  // A.7 moving an array element
  assert_eq(
    json_patch_test_apply([Move(from="/foo/1", path="/foo/3")], {
      "foo": ["all", "grass", "cows", "eat"],
    }),
    { "foo": ["all", "cows", "eat", "grass"] },
  )
  // A.8 testing a value: success leaves the document unchanged
  let a8 : Json = { "baz": "qux", "foo": ["a", 2, "c"] }
  assert_eq(
    json_patch_test_apply(
      [Test(path="/baz", value="qux"), Test(path="/foo/1", value=2)],
      a8,
    ),
    a8,
  )
  // A.9 testing a value: error
  assert_eq(
    json_patch_test_error([Test(path="/baz", value="bar")], { "baz": "qux" }),
    Some(@Data.JsonPatchError::TestFailed("/baz")),
  )
  // A.10 adding a nested member object
  assert_eq(
    json_patch_test_apply(
      [Add(path="/child", value={ "grandchild": Json::empty_object() })],
      { "foo": "bar" },
    ),
    { "foo": "bar", "child": { "grandchild": Json::empty_object() } },
  )
  // A.11 ignoring unrecognized elements
  let a11 = @Data.JsonPatch::from_json([
    { "op": "add", "path": "/baz", "value": "qux", "xyz": 123 },
  ])
  assert_eq(a11.apply({ "foo": "bar" }), { "foo": "bar", "baz": "qux" })
  // A.12 adding to a nonexistent target
  assert_eq(
    json_patch_test_error([Add(path="/baz/bat", value="qux")], { "foo": "bar" }),
    Some(@Data.JsonPatchError::ParentNotFound("add", "/baz/bat")),
  )
  // A.13 (duplicate "op" member) is a JSON-text concern: core's parser decides it.
  // A.14 ~ escape ordering
  let a14 : Json = { "/": 9, "~1": 10 }
  assert_eq(json_patch_test_apply([Test(path="/~01", value=10)], a14), a14)
  // A.15 comparing strings and numbers
  assert_eq(
    json_patch_test_error([Test(path="/~01", value="10")], a14),
    Some(@Data.JsonPatchError::TestFailed("/~01")),
  )
  // A.16 adding an array value
  assert_eq(
    json_patch_test_apply([Add(path="/foo/-", value=["abc", "def"])], {
      "foo": ["bar"],
    }),
    { "foo": ["bar", ["abc", "def"]] },
  )
}

///|
test "JsonPatch::get mirrors Effect's structural diff" {
  let old_value : Json = { "users": [{ "id": 1, "name": "Alice" }], "count": 1 }
  let new_value : Json = {
    "users": [{ "id": 1, "name": "Bob" }, { "id": 2, "name": "Charlie" }],
    "count": 2,
  }
  let patch = @Data.JsonPatch::get(old_value, new_value)
  assert_eq(patch.operations(), [
    Replace(path="/count", value=2),
    Replace(path="/users/0/name", value="Bob"),
    Add(path="/users/1", value={ "id": 2, "name": "Charlie" }),
  ])
  assert_eq(patch.apply(old_value), new_value)
  // identical values: empty patch
  assert_true(@Data.JsonPatch::get(old_value, old_value).is_empty())
  assert_eq(@Data.JsonPatch::get(1, 1).length(), 0)
  // primitives and type changes: a root replace
  assert_eq(@Data.JsonPatch::get(1, "1").operations(), [
    Replace(path="", value="1"),
  ])
  assert_eq(@Data.JsonPatch::get([1], { "a": 1 }).operations(), [
    Replace(path="", value={ "a": 1 }),
  ])
  // arrays: removals from the highest index down, additions in order
  assert_eq(@Data.JsonPatch::get([1, 2, 3, 4], [1, 9]).operations(), [
    Replace(path="/1", value=9),
    Remove(path="/3"),
    Remove(path="/2"),
  ])
  assert_eq(@Data.JsonPatch::get([1], [1, 2, 3]).operations(), [
    Add(path="/1", value=2),
    Add(path="/2", value=3),
  ])
  // objects: keys visited in code-unit order (not by length), tokens escaped
  let a : Json = { "zz": 1, "b": 1, "a/b": 1, "m~n": 1 }
  let b : Json = { "b": 2, "aaa": true, "a/b": 1, "m~n": [] }
  assert_eq(@Data.JsonPatch::get(a, b).operations(), [
    Add(path="/aaa", value=true),
    Replace(path="/b", value=2),
    Replace(path="/m~0n", value=[]),
    Remove(path="/zz"),
  ])
  assert_eq(@Data.JsonPatch::get(a, b).apply(a), b)
  // diff is an alias of get
  assert_eq(@Data.JsonPatch::diff(a, b), @Data.JsonPatch::get(a, b))
}

///|
test "JsonPatch::apply semantics: root, '-', immutability, sequencing" {
  let doc : Json = { "items": [1, 2, 3], "total": 6 }
  let before = doc.stringify()
  let out = json_patch_test_apply(
    [Add(path="/items/-", value=4), Replace(path="/total", value=10)],
    doc,
  )
  assert_eq(out, { "items": [1, 2, 3, 4], "total": 10 })
  // the input document is never mutated
  assert_eq(doc.stringify(), before)
  // Effect's module example
  assert_eq(
    json_patch_test_apply(
      [
        Add(path="/items/-", value="apple"),
        Replace(path="/count", value=5),
        Remove(path="/oldField"),
      ],
      { "items": [], "count": 3, "oldField": "value" },
    ),
    { "items": ["apple"], "count": 5 },
  )
  // empty patch returns the document
  assert_eq(@Data.JsonPatch::empty().apply(doc), doc)
  // root add / replace return the value; later ops see earlier results
  assert_eq(json_patch_test_apply([Replace(path="", value=[1])], doc), [1])
  assert_eq(
    json_patch_test_apply(
      [Add(path="", value={ "a": [] }), Add(path="/a/0", value="x")],
      doc,
    ),
    { "a": ["x"] },
  )
  // add at index == length appends; add on an existing member replaces it
  assert_eq(json_patch_test_apply([Add(path="/3", value=4)], [1, 2, 3]), [
    1, 2, 3, 4,
  ])
  assert_eq(json_patch_test_apply([Add(path="/0", value=0)], [1]), [0, 1])
  assert_eq(json_patch_test_apply([Add(path="/a", value=2)], { "a": 1 }), {
    "a": 2,
  })
  // null is a real value
  assert_eq(
    json_patch_test_apply([Replace(path="/a", value=Json::null())], { "a": 1 }),
    { "a": Json::null() },
  )
  // nested arrays and escaped keys
  assert_eq(
    json_patch_test_apply(
      [Remove(path="/a~1b/0/m~0n"), Replace(path="/a~1b/1", value="z")],
      { "a/b": [{ "m~n": 1, "k": 2 }, "y"] },
    ),
    { "a/b": [{ "k": 2 }, "z"] },
  )
  // copy and test complete the RFC op set
  assert_eq(
    json_patch_test_apply([Copy(from="/a", path="/b/-")], {
      "a": { "x": 1 },
      "b": [],
    }),
    { "a": { "x": 1 }, "b": [{ "x": 1 }] },
  )
  assert_eq(json_patch_test_apply([Copy(from="", path="/self")], { "a": 1 }), {
    "a": 1,
    "self": { "a": 1 },
  })
  assert_eq(json_patch_test_apply([Move(from="/a", path="")], { "a": [7] }), [7])
  // moving a location onto itself is a no-op
  assert_eq(json_patch_test_apply([Move(from="/a", path="/a")], { "a": 1 }), {
    "a": 1,
  })
  // test: numbers by value, objects regardless of member order, at the root too
  assert_eq(
    json_patch_test_error(
      [
        Test(path="/o", value={ "y": 2, "x": 1.0 }),
        Test(path="", value={ "o": { "x": 1, "y": 2 } }),
      ],
      { "o": { "x": 1, "y": 2 } },
    ),
    None,
  )
  // a failing op aborts the patch
  assert_eq(
    json_patch_test_error(
      [Add(path="/b", value=1), Test(path="/b", value=2), Remove(path="/a")],
      { "a": 1 },
    ),
    Some(@Data.JsonPatchError::TestFailed("/b")),
  )
}

///|
test "JsonPatch::apply error paths" {
  let doc : Json = { "a": [1, 2], "o": { "k": 1 }, "s": "str" }
  let err = fn(op : @Data.JsonPatchOperation) {
    json_patch_test_error([op], doc)
  }
  assert_eq(err(Remove(path="")), Some(@Data.JsonPatchError::RootRemove))
  assert_eq(
    err(Add(path="a", value=1)),
    Some(@Data.JsonPatchError::InvalidPointer("a")),
  )
  assert_eq(
    err(Add(path="/a~2", value=1)),
    Some(@Data.JsonPatchError::InvalidPointer("/a~2")),
  )
  // parent missing / not a container
  assert_eq(
    err(Add(path="/x/y", value=1)),
    Some(@Data.JsonPatchError::ParentNotFound("add", "/x/y")),
  )
  assert_eq(
    err(Replace(path="/s/0", value=1)),
    Some(@Data.JsonPatchError::ParentNotFound("replace", "/s/0")),
  )
  assert_eq(
    err(Remove(path="/a/5/x")),
    Some(@Data.JsonPatchError::ParentNotFound("remove", "/a/5/x")),
  )
  // array indexes
  assert_eq(
    err(Add(path="/a/3", value=1)),
    Some(@Data.JsonPatchError::IndexOutOfBounds("/a/3")),
  )
  assert_eq(
    err(Replace(path="/a/2", value=1)),
    Some(@Data.JsonPatchError::IndexOutOfBounds("/a/2")),
  )
  assert_eq(
    err(Remove(path="/a/2")),
    Some(@Data.JsonPatchError::IndexOutOfBounds("/a/2")),
  )
  assert_eq(
    err(Remove(path="/a/-")),
    Some(@Data.JsonPatchError::InvalidIndex("/a/-", "-")),
  )
  assert_eq(
    err(Replace(path="/a/-", value=1)),
    Some(@Data.JsonPatchError::InvalidIndex("/a/-", "-")),
  )
  assert_eq(
    err(Add(path="/a/01", value=1)),
    Some(@Data.JsonPatchError::InvalidIndex("/a/01", "01")),
  )
  assert_eq(
    err(Add(path="/a/x", value=1)),
    Some(@Data.JsonPatchError::InvalidIndex("/a/x", "x")),
  )
  assert_eq(
    err(Add(path="/a/-/x", value=1)),
    Some(@Data.JsonPatchError::InvalidIndex("/a/-/x", "-")),
  )
  // object members
  assert_eq(
    err(Remove(path="/o/zz")),
    Some(@Data.JsonPatchError::MissingProperty("/o/zz", "zz")),
  )
  assert_eq(
    err(Replace(path="/nope", value=1)),
    Some(@Data.JsonPatchError::MissingProperty("/nope", "nope")),
  )
  // move / copy / test sources
  assert_eq(
    err(Move(from="/nope", path="/x")),
    Some(@Data.JsonPatchError::PathNotFound("move", "/nope")),
  )
  assert_eq(
    err(Copy(from="/a/9", path="/x")),
    Some(@Data.JsonPatchError::PathNotFound("copy", "/a/9")),
  )
  assert_eq(
    err(Test(path="/a/-", value=1)),
    Some(@Data.JsonPatchError::InvalidIndex("/a/-", "-")),
  )
  assert_eq(
    err(Move(from="/o", path="/o/k/deep")),
    Some(@Data.JsonPatchError::MoveIntoDescendant("/o", "/o/k/deep")),
  )
  assert_eq(
    err(Move(from="", path="/o")),
    Some(@Data.JsonPatchError::MoveIntoDescendant("", "/o")),
  )
  assert_eq(
    @Data.JsonPatchError::IndexOutOfBounds("/a/3").to_string(),
    "Array index out of bounds at \"/a/3\".",
  )
  // single-operation apply
  let op : @Data.JsonPatchOperation = Add(path="/o/n", value=2)
  assert_eq(op.apply(doc), { "a": [1, 2], "o": { "k": 1, "n": 2 }, "s": "str" })
  assert_eq(op.op(), "add")
  assert_eq(op.path(), "/o/n")
}

///|
test "JsonPatch JSON encoding, decoding and helpers" {
  let ops : Array[@Data.JsonPatchOperation] = [
    Add(path="/a", value=[1]),
    Remove(path="/b"),
    Replace(path="/c", value=Json::null()),
    Move(from="/d", path="/e"),
    Copy(from="/f", path="/g"),
    Test(path="/h", value="v"),
  ]
  let patch = @Data.JsonPatch::from_array(ops)
  let encoded : Json = [
    { "op": "add", "path": "/a", "value": [1] },
    { "op": "remove", "path": "/b" },
    { "op": "replace", "path": "/c", "value": Json::null() },
    { "op": "move", "from": "/d", "path": "/e" },
    { "op": "copy", "from": "/f", "path": "/g" },
    { "op": "test", "path": "/h", "value": "v" },
  ]
  assert_eq(patch.to_json(), encoded)
  assert_eq(@Data.JsonPatch::from_json(encoded), patch)
  assert_eq(patch.operations().map(op => op.op()), [
    "add", "remove", "replace", "move", "copy", "test",
  ])
  assert_eq(
    @Data.JsonPatchOperation::from_json({ "op": "remove", "path": "/b" }),
    Remove(path="/b"),
  )
  assert_eq(ops[1].to_string(), "{\"op\":\"remove\",\"path\":\"/b\"}")
  assert_eq(
    @Data.JsonPatch::from_array(ops[1:2]).to_string(),
    "[{\"op\":\"remove\",\"path\":\"/b\"}]",
  )
  assert_eq(patch.length(), 6)
  assert_false(patch.is_empty())
  assert_true(@Data.JsonPatch::empty().is_empty())
  assert_eq(
    @Data.JsonPatch::from_array(ops[0:2])
    .concat(@Data.JsonPatch::from_array(ops[2:]))
    .operations(),
    ops,
  )
  // malformed documents
  let bad = fn(json : Json) -> Bool {
    try @Data.JsonPatch::from_json(json) catch {
      @Data.JsonPatchError::InvalidDocument(_) => true
      _ => false
    } noraise {
      _ => false
    }
  }
  assert_true(bad({ "op": "add" }))
  assert_true(bad([1]))
  assert_true(bad([{ "path": "/a" }]))
  assert_true(bad([{ "op": "add", "path": "/a" }]))
  assert_true(bad([{ "op": "add", "path": 1, "value": 1 }]))
  assert_true(bad([{ "op": "move", "path": "/a" }]))
  assert_true(bad([{ "op": "frobnicate", "path": "/a" }]))
  // "value": null is present, not missing
  assert_false(bad([{ "op": "test", "path": "/a", "value": Json::null() }]))
}

///|
// Deterministically decodes a Json value from a stream of small integers, so
// that the integrated shrinker of the array generator also shrinks documents.
fn json_patch_test_build(
  codes : Array[Int32],
  pos : Ref[Int32],
  depth : Int32,
) -> Json {
  let next = fn() -> Int32 {
    if pos.val < codes.length() {
      pos.val += 1
      codes[pos.val - 1]
    } else {
      0
    }
  }
  let keys = ["a", "b", "c", "a/b", "m~n", "", "-", "0", "01", "é"]
  let kind = next() % (if depth >= 3 { 6 } else { 10 })
  match kind {
    0 => Json::null()
    1 => Json::boolean(true)
    2 => Json::boolean(false)
    3 => Json::number((next() % 5).to_double())
    4 => Json::string(keys[next() % keys.length()])
    5 => Json::number(next().to_double() / 4.0 - 3.0)
    6 | 7 => {
      let items : Array[Json] = []
      for _ in 0..<(next() % 4) {
        items.push(json_patch_test_build(codes, pos, depth + 1))
      }
      Json::array(items)
    }
    _ => {
      let members : Map[String, Json] = Map([])
      for _ in 0..<(next() % 4) {
        let key = keys[next() % keys.length()]
        members[key] = json_patch_test_build(codes, pos, depth + 1)
      }
      Json::object(members)
    }
  }
}

///|
test "JsonPatch property: apply(get(a, b), a) == b over generated Json" {
  let codes = @Testing.Gen::int_between(0, 39).array_of(max_len=40)
  let mut containers = 0
  let report = @Testing.check_result(
    codes.zip(codes),
    pair => {
      let a = json_patch_test_build(pair.0, Ref(0), 0)
      let b = json_patch_test_build(pair.1, Ref(0), 0)
      if a is (Array(_) | Object(_)) && b is (Array(_) | Object(_)) {
        containers += 1
      }
      let a_text = a.stringify()
      let patch = @Data.JsonPatch::get(a, b)
      let out = patch.apply(a) catch {
        e => return Err("apply raised \{e} for \{patch}")
      }
      if out != b {
        return Err("apply(get(a, b), a) != b: \{patch}")
      }
      if a.stringify() != a_text {
        return Err("apply mutated its input")
      }
      if !@Data.JsonPatch::get(a, a).is_empty() ||
        !@Data.JsonPatch::get(b, b).is_empty() {
        return Err("get(x, x) is not empty")
      }
      if (a == b) != patch.is_empty() {
        return Err("patch emptiness disagrees with equality")
      }
      // the JSON encoding round trips and still applies
      let decoded = @Data.JsonPatch::from_json(patch.to_json()) catch {
        e => return Err("from_json raised \{e}")
      }
      if decoded != patch {
        return Err("to_json/from_json changed the patch")
      }
      // the reverse direction works on the result too
      let back = @Data.JsonPatch::get(out, a).apply(out) catch {
        e => return Err("reverse apply raised \{e}")
      }
      if back != a {
        return Err("reverse patch did not restore a")
      }
      Ok(())
    },
    runs=500,
    seed=6902UL,
  )
  assert_true(report.is_passed())
  // the generator must actually exercise nested diffs, not only root replaces
  assert_true(containers > 50)
}
