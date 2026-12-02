///|
fn audit_jp(s : String) -> Json {
  @json.parse(s) catch {
    _ => abort("bad json " + s)
  }
}

///|
/// Collect every "$ref" string in a JSON Schema tree.
fn audit_refs(j : Json, out : Array[String]) -> Unit {
  match j {
    Object(m) =>
      for k, v in m {
        match (k, v) {
          ("$ref", String(s)) => out.push(s)
          _ => audit_refs(v, out)
        }
      }
    Array(xs) =>
      for x in xs {
        audit_refs(x, out)
      }
    _ => ()
  }
}

///|
#derive(Eq, @debug.Debug)
enum AuditTree {
  Leaf(Int32)
  Node(Array[AuditTree])
}

///|
fn audit_tree_schema(identifier : String) -> @Schema.Schema[AuditTree] {
  let cell : Ref[@Schema.Schema[AuditTree]?] = { val: None, }
  let tree = @Schema.Schema::suspend(() => cell.val.unwrap(), identifier~)
  cell.val = Some(
    @Schema.Schema::union([
      @Schema.Schema::int().variant(n => AuditTree::Leaf(n), t => {
        match t {
          Leaf(n) => Some(n)
          _ => None
        }
      }),
      tree
      .array()
      .variant(xs => AuditTree::Node(xs), t => {
        match t {
          Node(xs) => Some(xs)
          _ => None
        }
      }),
    ]),
  )
  tree
}

///|
test "JSON Schema $ref keys are JSON-Pointer escaped and percent-encoded" {
  let id = "a/b~c d%é"
  let doc = audit_tree_schema(id).array().to_json_schema_document()
  assert_true(doc.definitions.contains(id))
  let refs : Array[String] = []
  audit_refs(doc.to_json(), refs)
  assert_true(refs.length() > 0)
  for r in refs {
    // RFC 6901 escapes plus URI-fragment percent-encoding (Effect formatUriFragmentToken)
    assert_eq(r, "#/$defs/a~1b~0c%20d%25%C3%A9")
    assert_eq(@Schema.get_reference_key(r), Some(id))
  }
  // Draft-07 rendering keeps the encoded key under definitions
  let refs07 : Array[String] = []
  audit_refs(doc.to_json(dialect=Draft07), refs07)
  for r in refs07 {
    assert_eq(r, "#/definitions/a~1b~0c%20d%25%C3%A9")
  }
  // the exported document compiles back into an equivalent validator
  let back = @Schema.Schema::from_json_schema_document(doc)
  assert_true(back.decode_result(audit_jp("[[1,[2,[3]]],4]")) is Ok(_))
  assert_true(back.decode_result(audit_jp("[[1,[\"x\"]]]")) is Err(_))
}

///|
test "JSON Schema refs always resolve inside the exported document" {
  let ids = ["Tree", "with space", "slash/name", "tilde~name", "#hash", "100%"]
  for id in ids {
    let doc = audit_tree_schema(id).to_json_schema_document()
    let refs : Array[String] = []
    audit_refs(doc.to_json(), refs)
    assert_true(refs.length() > 0, msg="no refs for \{id}")
    for r in refs {
      match @Schema.get_reference_key(r) {
        Some(key) =>
          assert_true(doc.definitions.contains(key), msg="dangling \{r}")
        None => fail("unresolvable ref \{r} for identifier \{id}")
      }
    }
  }
}

///|
test "to_json(dialect=Draft04) is self-contained and uses Draft-04 keywords" {
  let schema = @Schema.Schema::struct2(
    @Schema.Field::required("tree", audit_tree_schema("Node")),
    @Schema.Field::required(
      "score",
      @Schema.Schema::double().check(@Schema.is_greater_than(0.0)),
    ),
    build=(a, b) => (a, b),
    deconstruct=t => t,
  )
  let doc = schema.to_json_schema_document()
  let d4 = doc.to_json(dialect=Draft04)
  match d4 {
    Object(root) => {
      assert_eq(root.get("$schema"), Some(Json::string(@Schema.draft_04_uri)))
      assert_false(root.contains("$defs"))
      let defs = match root.get("definitions") {
        Some(Object(d)) => d
        _ => fail("missing definitions")
      }
      let refs : Array[String] = []
      audit_refs(d4, refs)
      assert_true(refs.length() > 0)
      for r in refs {
        assert_true(r.has_prefix("#/definitions/"), msg=r)
        let key = r.to_array()[14:] |> String::from_array
        assert_true(defs.contains(key), msg="dangling \{r}")
      }
      match root.get("properties") {
        Some(Object(props)) =>
          match props.get("score") {
            Some(Object(score)) => {
              assert_eq(score.get("minimum"), Some(Json::number(0.0)))
              assert_eq(
                score.get("exclusiveMinimum"),
                Some(Json::boolean(true)),
              )
            }
            _ => fail("missing score")
          }
        _ => fail("missing properties")
      }
    }
    _ => fail("expected object")
  }
}

///|
test "tagged_union with plain object variants round-trips and exports the tag" {
  // plain object variants (no tag field), each encoding only its own case
  let a_only = @Schema.Schema::struct1(
    @Schema.Field::required("v", @Schema.Schema::int()),
    build=v => v,
    deconstruct=v => v,
  ).variant(v => (Ok(v) : Result[Int32, String]), r => {
    match r {
      Ok(v) => Some(v)
      Err(_) => None
    }
  })
  let b_only = @Schema.Schema::struct1(
    @Schema.Field::required("w", @Schema.Schema::string()),
    build=w => w,
    deconstruct=w => w,
  ).variant(w => (Err(w) : Result[Int32, String]), r => {
    match r {
      Err(w) => Some(w)
      Ok(_) => None
    }
  })
  let u : @Schema.Schema[Result[Int32, String]] = @Schema.Schema::tagged_union([
    ("a", a_only),
    ("b", b_only),
  ])
  assert_eq(u.encode(Ok(5)), audit_jp("{\"_tag\":\"a\",\"v\":5}"))
  assert_eq(u.encode(Err("x")), audit_jp("{\"_tag\":\"b\",\"w\":\"x\"}"))
  assert_eq(u.decode(u.encode(Ok(5))), Ok(5))
  assert_eq(u.decode(u.encode(Err("x"))), Err("x"))
  // strict decoding does not flag the discriminator as an excess property
  assert_eq(
    u.decode(
      audit_jp("{\"_tag\":\"b\",\"w\":\"y\"}"),
      on_excess_property=Reject,
    ),
    Err("y"),
  )
  assert_true(
    u.decode_result(
      audit_jp("{\"_tag\":\"b\",\"w\":\"y\",\"z\":1}"),
      on_excess_property=Reject,
    )
    is Err(_),
  )
  // JSON Schema: each variant requires its const discriminator
  match u.to_json_schema() {
    Object(root) =>
      match root.get("oneOf") {
        Some(Array(variants)) => {
          assert_eq(variants.length(), 2)
          for i, tag in ["a", "b"] {
            match variants[i] {
              Object(v) => {
                match v.get("properties") {
                  Some(Object(props)) =>
                    assert_eq(
                      props.get("_tag"),
                      Some(
                        Json::object({
                          "type": Json::string("string"),
                          "enum": Json::array([Json::string(tag)]),
                        }),
                      ),
                    )
                  _ => fail("variant without properties")
                }
                match v.get("required") {
                  Some(Array(req)) =>
                    assert_true(req.contains(Json::string("_tag")))
                  _ => fail("variant without required")
                }
              }
              _ => fail("variant not an object")
            }
          }
        }
        _ => fail("expected oneOf")
      }
    _ => fail("expected object")
  }
  // tagged_struct variants keep a single discriminator
  let ts = @Schema.Schema::tagged_union([
    (
      "c",
      @Schema.Schema::tagged_struct(
        "c",
        @Schema.Fields::one(@Schema.Field::required("n", @Schema.Schema::int())),
      ),
    ),
  ])
  assert_eq(ts.encode(3), audit_jp("{\"_tag\":\"c\",\"n\":3}"))
  assert_eq(
    ts.decode(audit_jp("{\"_tag\":\"c\",\"n\":3}"), on_excess_property=Reject),
    3,
  )
}

///|
test "property: decode issue paths point at the offending array element and key" {
  let item = @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::optional("tags", @Schema.Schema::string().array()),
    build=(a, b) => (a, b),
    deconstruct=t => t,
  )
  let schema = item.array()
  let gen = @Testing.Gen::int_between(1, 8).flat_map(n => {
    @Testing.Gen::int_between(0, n - 1).map(bad => (n, bad))
  })
  let report = @Testing.check_result(
    gen,
    input => {
      let (n, bad) = input
      let items : Array[Json] = []
      for i in 0..<n {
        items.push(
          if i == bad {
            Json::object({ "id": Json::string("no") })
          } else {
            Json::object({ "id": Json::number(i.to_double()) })
          },
        )
      }
      match schema.decode_result(Json::array(items)) {
        Ok(_) => Err("decoded an invalid element")
        Err(issue) => {
          let flat = issue.flatten()
          if flat.length() != 1 {
            return Err("expected one leaf, got \{flat.length()}")
          }
          if flat[0].path != [@Schema.PathSegment::Index(bad), Key("id")] {
            return Err(
              "wrong path " + @Schema.PathSegment::format_path(flat[0].path),
            )
          }
          if flat[0].message != "Expected number, got \"no\"" {
            return Err("wrong message " + flat[0].message)
          }
          Ok(())
        }
      }
    },
    runs=100,
    seed=11UL,
  )
  assert_true(report.is_passed(), msg=@debug.to_string(report))
}

///|
test "property: recursive suspend schema round-trips generated trees" {
  let tree = audit_tree_schema("AuditTree")
  let samples = tree.sample(seed=5UL, count=60)
  assert_eq(samples.length(), 60)
  for t in samples {
    let encoded = tree.encode(t)
    assert_eq(tree.decode(encoded), t)
    assert_eq(tree.encode(tree.decode(encoded)), encoded)
  }
  // deep nesting decodes without blowing the stack
  let mut deep = AuditTree::Leaf(0)
  for _ in 0..<200 {
    deep = Node([deep])
  }
  assert_eq(tree.decode(tree.encode(deep)), deep)
}

///|
test "union issues list every member failure and OneOf reports ambiguity" {
  let u = @Schema.Schema::union([
    @Schema.Schema::string().check(@Schema.is_min_length(3)),
    @Schema.Schema::string().check(@Schema.is_uppercased()),
  ])
  match u.decode_result(Json::string("ab")) {
    Err(issue) => {
      let msgs = issue.flatten().map(f => f.message)
      assert_eq(msgs, [
        "Expected a value with a length of at least 3, got \"ab\"", "Expected a string with all characters in uppercase, got \"ab\"",
      ])
    }
    Ok(_) => fail("expected failure")
  }
  let one = @Schema.Schema::union(
    [
      @Schema.Schema::string().check(@Schema.is_min_length(1)),
      @Schema.Schema::string().check(@Schema.is_max_length(5)),
    ],
    mode=OneOf,
  )
  assert_eq(one.decode(Json::string("abcdefg")), "abcdefg")
  match one.decode_result(Json::string("abc")) {
    Err(OneOf(..)) => ()
    other => fail("expected OneOf issue, got " + @debug.to_string(other))
  }
}

///|
fn hostile_nested_tree(depth : Int32) -> Json {
  let mut j : Json = Json::number(1.0)
  for _ in 0..<depth {
    j = Json::array([j])
  }
  j
}

///|
test "suspend: recursion is bounded instead of overflowing the stack" {
  let schema = audit_tree_schema("HostileTree")
  // 250 levels decode, encode and validate fine on every target.
  let ok = hostile_nested_tree(250)
  let tree = schema.decode(ok)
  assert_eq(schema.encode(tree), ok)
  schema.validate(tree)
  // 100k levels (a hand-built Json, beyond what JSON text parsing allows) fail
  // with an issue instead of crashing.
  let deep = hostile_nested_tree(100_000)
  let msg = try {
    ignore(schema.decode(deep))
    ""
  } catch {
    e => Show::to_string(e)
  }
  assert_true(msg.contains("Maximum recursion depth of 256 exceeded"), msg~)
  // The counter unwinds after a failure: the next decode still works.
  assert_eq(schema.decode(ok), tree)
}
