///|
#derive(Eq, @debug.Debug)
struct User {
  id : Int32
  name : String
  email : String?
  role : String
  tags : Array[String]
}

///|
#derive(Eq, @debug.Debug)
enum Color {
  Red
  Green
  Blue
}

///|
#derive(Eq, @debug.Debug)
enum Shape {
  Circle(Double)
  Rect(Double, Double)
}

///|
#derive(Eq, @debug.Debug)
enum IntTree {
  Leaf(Int32)
  Branch(IntTree, IntTree)
}

///|
#derive(Eq, @debug.Debug, ToJson, @json.FromJson)
struct Point2D {
  x : Int32
  y : Int32
}

///|
#derive(Eq, @debug.Debug)
struct UserId(String)

///|
fn[A] gen_from_schema(schema : @Schema.Schema[A]) -> @Testing.Gen[A] {
  @Testing.Gen::make((rng, size) => {
    let val = schema.generate(rng, size~) catch {
      e => abort("schema.generate failed in test: \{e}")
    }
    @Testing.ShrinkTree::singleton(val)
  })
}

///|
test "primitives: string, bool, int, int64, double, number, null, json, bigint, never" {
  // string & helpers
  assert_eq(@Schema.Schema::string().decode(Json::string("hi")), "hi")
  assert_true(
    @Schema.Schema::string().decode_result(Json::number(1.0)) is Err(_),
  )
  assert_true(@Schema.Schema::non_empty_string().is_(Json::string("a")))
  assert_false(@Schema.Schema::non_empty_string().is_(Json::string("")))
  assert_true(@Schema.Schema::trimmed().is_(Json::string("ok")))
  assert_false(@Schema.Schema::trimmed().is_(Json::string(" ok")))

  // bool
  assert_eq(@Schema.Schema::bool().decode(Json::boolean(true)), true)
  assert_eq(@Schema.Schema::bool().encode(false), Json::boolean(false))
  assert_false(@Schema.Schema::bool().is_(Json::string("true")))

  // int, natural, port
  assert_eq(@Schema.Schema::int().decode(Json::number(42.0)), 42)
  assert_false(@Schema.Schema::int().is_(Json::number(3.5)))
  assert_true(@Schema.Schema::natural().is_(Json::number(0.0)))
  assert_false(@Schema.Schema::natural().is_(Json::number(-1.0)))
  assert_true(@Schema.Schema::port().is_(Json::number(8080.0)))
  assert_false(@Schema.Schema::port().is_(Json::number(70000.0)))

  // int64 safe vs large string
  let big : Int64 = 9223372036854775807L
  let big_json = @Schema.Schema::int64().encode(big)
  assert_eq(big_json, Json::string("9223372036854775807"))
  assert_eq(@Schema.Schema::int64().decode(big_json), big)
  assert_eq(@Schema.Schema::int64().encode(42L), Json::number(42.0))
  assert_eq(@Schema.Schema::int64().decode(Json::number(42.0)), 42L)

  // double (finite) vs number (allows NaN/Infinity strings)
  assert_eq(@Schema.Schema::double().decode(Json::number(2.5)), 2.5)
  assert_true(
    @Schema.Schema::double().encode_result(@double.infinity) is Err(_),
  )
  assert_true(
    @Schema.Schema::double().validate_result(@double.not_a_number) is Err(_),
  )
  assert_eq(
    @Schema.Schema::number().encode(@double.infinity),
    Json::string("Infinity"),
  )
  assert_eq(
    @Schema.Schema::number().decode(Json::string("-Infinity")),
    @double.neg_infinity,
  )
  let nan = @Schema.Schema::number().decode(Json::string("NaN"))
  assert_true(nan != nan)

  // null, json/unknown, never
  assert_eq(@Schema.Schema::null().decode(Json::null()), ())
  assert_eq(@Schema.Schema::null().encode(()), Json::null())
  let sample_j : Json = { "a": [1, true, null] }
  assert_eq(@Schema.Schema::json().decode(sample_j), sample_j)
  assert_true(
    (@Schema.Schema::never() : @Schema.Schema[Int32]).decode_result(
      Json::null(),
    )
    is Err(_),
  )

  // bigint
  let bi = @Schema.Schema::bigint().decode(
    Json::string("123456789012345678901234567890"),
  )
  assert_eq(
    @Schema.Schema::bigint().encode(bi),
    Json::string("123456789012345678901234567890"),
  )
  assert_false(@Schema.Schema::bigint().is_(Json::string("12.3")))
}

///|
test "literals, enum_of, declare_, from_json_traits" {
  let lit = @Schema.Schema::literal("active")
  assert_eq(lit.decode(Json::string("active")), "active")
  assert_false(lit.is_(Json::string("inactive")))

  let lits = @Schema.Schema::literals(["GET", "POST", "PUT"])
  assert_eq(lits.decode(Json::string("POST")), "POST")
  assert_false(lits.is_(Json::string("DELETE")))

  let color = @Schema.Schema::enum_of([
    ("red", Color::Red),
    ("green", Color::Green),
    ("blue", Color::Blue),
  ])
  assert_eq(color.decode(Json::string("green")), Color::Green)
  assert_eq(color.encode(Color::Blue), Json::string("blue"))
  assert_false(color.is_(Json::string("yellow")))

  // ToJson / FromJson trait interop
  let point_schema : @Schema.Schema[Point2D] = @Schema.Schema::from_json_traits(
    expected="Point2D",
    arbitrary=(rng, _) => { x: rng.next_int(100), y: rng.next_int(100), },
  )
  let p = Point2D::{ x: 3, y: 7, }
  let encoded = point_schema.encode(p)
  assert_eq(point_schema.decode(encoded), p)
  assert_true(point_schema.decode_result(Json::string("bad")) is Err(_))
}

///|
test "nullable, with_default, arrays, chunk, tuples, records, map_entries" {
  // nullable & with_default
  let opt_int = @Schema.Schema::int().nullable()
  assert_eq(opt_int.decode(Json::null()), None)
  assert_eq(opt_int.decode(Json::number(9.0)), Some(9))
  assert_eq(opt_int.encode(None), Json::null())
  assert_eq(opt_int.encode(Some(9)), Json::number(9.0))

  let def_int = @Schema.Schema::int().with_default(7)
  assert_eq(def_int.decode(Json::null()), 7)
  assert_eq(def_int.decode(Json::number(11.0)), 11)

  // arrays, non_empty_array, unique_array, chunk
  let arr = @Schema.Schema::int().non_empty_array()
  assert_eq(arr.decode([1, 2, 3]), [1, 2, 3])
  assert_false(arr.is_([]))

  let uniq = @Schema.Schema::string().unique_array()
  assert_true(uniq.is_(["a", "b"]))
  assert_false(uniq.is_(["a", "a"]))

  let chunk_s = @Schema.Schema::int().chunk()
  let c = chunk_s.decode([10, 20])
  assert_eq(c.to_array(), [10, 20])
  assert_eq(chunk_s.encode(c), [10, 20])

  // tuples 2..5
  let t2 = @Schema.Schema::tuple2(
    @Schema.Schema::string(),
    @Schema.Schema::int(),
  )
  assert_eq(t2.decode(["a", 1]), ("a", 1))
  assert_eq(t2.encode(("a", 1)), ["a", 1])
  // missing slot + excess element
  assert_true(t2.decode_result(["a"]) is Err(_))
  assert_true(t2.decode_result(["a", 1, 2]) is Err(_))

  let t3 = @Schema.Schema::tuple3(
    @Schema.Schema::int(),
    @Schema.Schema::bool(),
    @Schema.Schema::string(),
  )
  assert_eq(t3.decode([1, true, "x"]), (1, true, "x"))

  let t4 = @Schema.Schema::tuple4(
    @Schema.Schema::int(),
    @Schema.Schema::int(),
    @Schema.Schema::int(),
    @Schema.Schema::int(),
  )
  assert_eq(t4.decode([1, 2, 3, 4]), (1, 2, 3, 4))

  let t5 = @Schema.Schema::tuple5(
    @Schema.Schema::int(),
    @Schema.Schema::int(),
    @Schema.Schema::int(),
    @Schema.Schema::int(),
    @Schema.Schema::int(),
  )
  assert_eq(t5.decode([1, 2, 3, 4, 5]), (1, 2, 3, 4, 5))

  // record with key check
  let rec = @Schema.Schema::record(
    @Schema.Schema::int(),
    key=@Schema.Schema::string().check(@Schema.is_starting_with("k_")),
  )
  let decoded_rec = rec.decode({ "k_a": 1, "k_b": 2 })
  assert_eq(decoded_rec.get("k_a"), Some(1))
  assert_true(rec.decode_result({ "bad": 1 }) is Err(_))

  // map_entries with Int keys
  let int_map = @Schema.Schema::map_entries(
    @Schema.Schema::int(),
    @Schema.Schema::string(),
  )
  let m = int_map.decode([[1, "one"], [2, "two"]])
  assert_eq(m.get(2), Some("two"))
}

///|
test "struct builders (1..8, Fields, optional, defaults, excess properties)" {
  let user_schema = @Schema.Schema::struct5(
    @Schema.Field::required(
      "id",
      @Schema.Schema::int().check(@Schema.is_positive()),
    ),
    @Schema.Field::required("name", @Schema.Schema::non_empty_string()),
    @Schema.Field::optional_or_null(
      "email",
      @Schema.Schema::string().check(@Schema.is_email()),
    ),
    @Schema.Field::with_default("role", @Schema.Schema::string(), "member"),
    @Schema.Field::with_default_fn("tags", @Schema.Schema::string().array(), () => {
      []
    }),
    build=(id, name, email, role, tags) => { id, name, email, role, tags, },
    deconstruct=u => (u.id, u.name, u.email, u.role, u.tags),
  )

  let u = user_schema.decode({ "id": 1, "name": "Ada", "email": null })
  assert_eq(u, { id: 1, name: "Ada", email: None, role: "member", tags: [], })
  let encoded = user_schema.encode(u)
  assert_eq(user_schema.decode(encoded), u)

  // Excess property ignore vs reject
  let with_extra : Json = { "id": 2, "name": "Bob", "extra": 99 }
  assert_true(user_schema.decode_result(with_extra) is Ok(_))
  match user_schema.decode_result(with_extra, on_excess_property=Reject) {
    Err(issue) => {
      let flat = issue.format_flat()
      assert_true(flat.contains("extra"))
      assert_true(flat.contains("Unexpected key"))
    }
    Ok(_) => abort("expected excess property rejection")
  }

  // struct1, struct2, struct3, struct4, struct6, struct7, struct8 smoke
  let s1 = @Schema.Schema::struct1(
    @Schema.Field::required("a", @Schema.Schema::int()),
    build=a => a,
    deconstruct=a => a,
  )
  assert_eq(s1.decode({ "a": 5 }), 5)

  let s8 = @Schema.Schema::struct8(
    @Schema.Field::required("a", @Schema.Schema::int()),
    @Schema.Field::required("b", @Schema.Schema::int()),
    @Schema.Field::required("c", @Schema.Schema::int()),
    @Schema.Field::required("d", @Schema.Schema::int()),
    @Schema.Field::required("e", @Schema.Schema::int()),
    @Schema.Field::required("f", @Schema.Schema::int()),
    @Schema.Field::required("g", @Schema.Schema::int()),
    @Schema.Field::required("h", @Schema.Schema::int()),
    build=(a, b, c, d, e, f, g, h) => a + b + c + d + e + f + g + h,
    deconstruct=n => (n, 0, 0, 0, 0, 0, 0, 0),
  )
  assert_eq(
    s8.decode({ "a": 1, "b": 2, "c": 3, "d": 4, "e": 5, "f": 6, "g": 7, "h": 8 }),
    36,
  )
}

///|
test "unions, tagged_union, OneOf, and recursive suspend schema" {
  let circle = @Schema.Schema::tagged_struct(
    "circle",
    @Schema.Fields::one(
      @Schema.Field::required(
        "r",
        @Schema.Schema::double().check(@Schema.is_positive()),
      ),
    ),
  ).variant(r => Shape::Circle(r), s => {
    match s {
      Circle(r) => Some(r)
      _ => None
    }
  })

  let rect = @Schema.Schema::tagged_struct(
    "rect",
    @Schema.Fields::one(@Schema.Field::required("w", @Schema.Schema::double())).and_field(
      @Schema.Field::required("h", @Schema.Schema::double()),
    ),
  ).variant(p => Shape::Rect(p.0, p.1), s => {
    match s {
      Rect(w, h) => Some((w, h))
      _ => None
    }
  })

  let shape = @Schema.Schema::tagged_union([("circle", circle), ("rect", rect)])
  assert_eq(shape.decode({ "_tag": "circle", "r": 3.5 }), Circle(3.5))
  assert_eq(
    shape.decode({ "_tag": "rect", "w": 2.0, "h": 4.0 }),
    Rect(2.0, 4.0),
  )
  assert_eq(shape.encode(Circle(3.5)), { "_tag": "circle", "r": 3.5 })
  assert_true(shape.decode_result({ "_tag": "triangle" }) is Err(_))
  assert_true(shape.decode_result({ "r": 1.0 }) is Err(_))

  // OneOf rejects overlapping members
  let overlap = @Schema.Schema::union(
    [
      @Schema.Schema::int(),
      @Schema.Schema::int().check(@Schema.is_non_negative()),
    ],
    mode=OneOf,
  )
  assert_true(overlap.decode_result(Json::number(-3.0)) is Ok(-3))
  match overlap.decode_result(Json::number(5.0)) {
    Err(OneOf(..)) => ()
    _ => abort("expected OneOf issue")
  }

  // Recursive tree via suspend
  let tree_ref : Ref[@Schema.Schema[IntTree]?] = { val: None, }
  let tree = @Schema.Schema::suspend(
    () => tree_ref.val.unwrap(),
    identifier="IntTree",
  )
  let leaf_s = @Schema.Schema::tagged_struct(
    "leaf",
    @Schema.Fields::one(@Schema.Field::required("v", @Schema.Schema::int())),
  ).variant(v => IntTree::Leaf(v), t => {
    match t {
      Leaf(v) => Some(v)
      _ => None
    }
  })
  let branch_s = @Schema.Schema::tagged_struct(
    "branch",
    @Schema.Fields::one(@Schema.Field::required("left", tree)).and_field(
      @Schema.Field::required("right", tree),
    ),
  ).variant(p => IntTree::Branch(p.0, p.1), t => {
    match t {
      Branch(l, r) => Some((l, r))
      _ => None
    }
  })
  tree_ref.val = Some(
    @Schema.Schema::tagged_union([("leaf", leaf_s), ("branch", branch_s)]),
  )

  let sample_tree = Branch(Leaf(1), Branch(Leaf(2), Leaf(3)))
  let encoded = tree.encode(sample_tree)
  assert_eq(tree.decode(encoded), sample_tree)
  // Sample generation must terminate on recursive schema
  let generated = tree.sample(seed=42UL, count=15)
  assert_eq(generated.length(), 15)
  for t in generated {
    assert_eq(tree.decode(tree.encode(t)), t)
  }
}

///|
test "checks, refinements, cross-field filter_issues, and abort" {
  // String checks
  let slug = @Schema.Schema::string()
    .check(@Schema.is_between_length(3, 20))
    .check(@Schema.is_trimmed())
    .check(@Schema.is_lowercased())
    .check(@Schema.is_ascii())
    .check(@Schema.is_starting_with("a"))
    .check(@Schema.is_ending_with("z"))
    .check(@Schema.is_including("-"))
  assert_true(slug.is_(Json::string("alpha-z")))
  assert_false(slug.is_(Json::string("Alpha-z")))

  // Format checks
  assert_true(
    @Schema.Schema::string()
    .check(@Schema.is_uuid())
    .is_(Json::string("550e8400-e29b-41d4-a716-446655440000")),
  )
  assert_true(
    @Schema.Schema::string()
    .check(@Schema.is_email())
    .is_(Json::string("ada@example.org")),
  )
  assert_false(
    @Schema.Schema::string()
    .check(@Schema.is_email())
    .is_(Json::string("not-an-email")),
  )
  assert_true(
    @Schema.Schema::string()
    .check(@Schema.is_date())
    .is_(Json::string("2026-12-01")),
  )
  assert_true(
    @Schema.Schema::string()
    .check(@Schema.is_date_time())
    .is_(Json::string("2026-12-01T12:30:00Z")),
  )

  // Numeric checks
  let even_pct = @Schema.Schema::int()
    .check(@Schema.is_between(minimum=0, maximum=100))
    .check(@Schema.is_multiple_of(2))
  assert_true(even_pct.is_(Json::number(42.0)))
  assert_false(even_pct.is_(Json::number(43.0)))
  assert_false(even_pct.is_(Json::number(102.0)))

  // Newtype refine
  let user_id_schema = @Schema.Schema::string().refine(
    s => if s.has_prefix("usr_") { Some(UserId(s)) } else { None },
    id => id.0,
    expected="a user id starting with usr_",
  )
  assert_eq(user_id_schema.decode(Json::string("usr_123")), UserId("usr_123"))
  assert_eq(user_id_schema.encode(UserId("usr_123")), Json::string("usr_123"))
  assert_false(user_id_schema.is_(Json::string("abc")))

  // Cross-field check with Pointer paths + abort check
  let range_schema = @Schema.Schema::struct2(
    @Schema.Field::required("min", @Schema.Schema::int()),
    @Schema.Field::required("max", @Schema.Schema::int()),
    build=(lo, hi) => (lo, hi),
    deconstruct=p => p,
  ).check(
    @Schema.make_filter_issues(
      p => {
        if p.0 <= p.1 {
          []
        } else {
          [
            @Schema.Issue::InvalidValue(
              actual=Some(Json::number(p.1.to_double())),
              message="max must be >= min",
            ).at([@Schema.PathSegment::Key("max")]),
          ]
        }
      },
      expected="valid range",
    ),
  )
  assert_true(range_schema.is_({ "min": 1, "max": 5 }))
  match range_schema.decode_result({ "min": 10, "max": 2 }) {
    Err(issue) =>
      assert_true(issue.format_flat().contains("max: max must be >= min"))
    Ok(_) => abort("expected range error")
  }

  // Check::abort stops later checks
  let aborted = @Schema.Schema::string()
    .check(@Schema.is_non_empty().abort())
    .check(@Schema.is_min_length(5))
  match aborted.decode_result(Json::string("")) {
    Err(issue) => assert_eq(issue.flatten().length(), 1)
    Ok(_) => abort("expected abort error")
  }
}

///|
test "built-in transforms: strings, duration, byte_size, sem_ver, redacted, binary, json_string" {
  assert_eq(
    @Schema.Schema::number_from_string().decode(Json::string("3.25")),
    3.25,
  )
  assert_eq(@Schema.Schema::int_from_string().decode(Json::string("-42")), -42)
  assert_eq(
    @Schema.Schema::int64_from_string().decode(Json::string("9007199254740999")),
    9007199254740999L,
  )
  assert_eq(
    @Schema.Schema::bool_from_string().decode(Json::string("true")),
    true,
  )
  assert_eq(@Schema.Schema::trim().decode(Json::string("  hi  ")), "hi")
  assert_eq(@Schema.Schema::to_lower_case().decode(Json::string("AbC")), "abc")
  assert_eq(@Schema.Schema::to_upper_case().decode(Json::string("AbC")), "ABC")
  assert_eq(@Schema.Schema::capitalize().decode(Json::string("hello")), "Hello")
  assert_eq(
    @Schema.Schema::uncapitalize().decode(Json::string("Hello")),
    "hello",
  )

  // Duration
  let d = @Schema.Schema::duration().decode(Json::string("500ms"))
  assert_eq(d, @Concurrent.Duration::millis(500L))
  assert_eq(@Schema.Schema::duration().encode(d), Json::string("500ms"))
  assert_eq(
    @Schema.Schema::duration_from_millis().decode(Json::number(250.0)),
    @Concurrent.Duration::millis(250L),
  )
  assert_eq(
    @Schema.Schema::duration_from_nanos().decode(Json::number(1000.0)),
    @Concurrent.Duration::nanos(1000L),
  )

  // ByteSize
  let bs = @Schema.Schema::byte_size().decode(Json::string("64 KiB"))
  assert_eq(bs, @Data.ByteSize::kib(64L))
  assert_eq(@Schema.Schema::byte_size().encode(bs), Json::string("64 KiB"))
  let odd_bs = @Data.ByteSize::bytes(1500L)
  assert_eq(
    @Schema.Schema::byte_size().decode(
      @Schema.Schema::byte_size().encode(odd_bs),
    ),
    odd_bs,
  )
  assert_eq(
    @Schema.Schema::byte_size_from_int64().decode(Json::number(1024.0)),
    @Data.ByteSize::bytes(1024L),
  )

  // SemVer
  let sv = @Schema.Schema::sem_ver().decode(Json::string("1.4.2-beta.1"))
  assert_eq(@Schema.Schema::sem_ver().encode(sv), Json::string("1.4.2-beta.1"))

  // Redacted: decode allowed, encode forbidden; redacted_from_value allows encode
  let secret_s = @Schema.Schema::redacted(@Schema.Schema::non_empty_string())
  let sec = secret_s.decode(Json::string("top-secret"))
  assert_eq(sec.value(), "top-secret")
  match secret_s.encode_result(sec) {
    Err(Forbidden(..)) => ()
    _ => abort("expected Forbidden encoding Redacted")
  }
  let bidir_sec = @Schema.Schema::redacted_from_value(@Schema.Schema::string())
  assert_eq(bidir_sec.encode(sec), Json::string("top-secret"))

  // Binary & text encodings
  let raw : Bytes = b"hello world!"
  let b64 = @Schema.Schema::bytes_from_base64()
  assert_eq(b64.decode(b64.encode(raw)), raw)
  let b64u = @Schema.Schema::bytes_from_base64_url()
  assert_eq(b64u.decode(b64u.encode(raw)), raw)
  let hx = @Schema.Schema::bytes_from_hex()
  assert_eq(hx.decode(hx.encode(raw)), raw)

  assert_eq(
    @Schema.Schema::string_from_base64().decode(
      @Schema.Schema::string_from_base64().encode("moonbit"),
    ),
    "moonbit",
  )
  assert_eq(
    @Schema.Schema::string_from_base64_url().decode(
      @Schema.Schema::string_from_base64_url().encode("a+b/c=d"),
    ),
    "a+b/c=d",
  )
  assert_eq(
    @Schema.Schema::string_from_hex().decode(
      @Schema.Schema::string_from_hex().encode("café"),
    ),
    "café",
  )
  assert_eq(
    @Schema.Schema::string_from_uri_component().decode(
      @Schema.Schema::string_from_uri_component().encode("hello world/a?b=1"),
    ),
    "hello world/a?b=1",
  )

  // from_json_string + decode_json_string / encode_json_string
  let embedded = @Schema.Schema::from_json_string(@Schema.Schema::int().array())
  assert_eq(embedded.decode(Json::string("[1,2,3]")), [1, 2, 3])
  assert_eq(embedded.encode([1, 2, 3]), Json::string("[1,2,3]"))

  let pair_s = @Schema.Schema::tuple2(
    @Schema.Schema::string(),
    @Schema.Schema::int(),
  )
  let text = pair_s.encode_json_string(("age", 30))
  assert_eq(pair_s.decode_json_string(text), ("age", 30))
  assert_true(pair_s.decode_json_string_result("{bad json") is Err(_))
}

///|
test "error accumulation vs fail-fast, formatters, Exit/Option/asserts" {
  let profile = @Schema.Schema::struct3(
    @Schema.Field::required("name", @Schema.Schema::non_empty_string()),
    @Schema.Field::required(
      "age",
      @Schema.Schema::int().check(@Schema.is_between(minimum=0, maximum=150)),
    ),
    @Schema.Field::required("scores", @Schema.Schema::int().array()),
    build=(a, b, c) => (a, b, c),
    deconstruct=t => t,
  )

  let bad : Json = { "name": "", "age": 200, "scores": [10, "oops", false] }

  // All mode accumulates all 4 leaf errors
  match profile.decode_result(bad, errors=All) {
    Err(issue) => {
      let leaves = issue.flatten()
      assert_eq(leaves.length(), 4)
      let flat = issue.format_flat()
      assert_true(flat.contains("name:"))
      assert_true(flat.contains("age:"))
      assert_true(flat.contains("scores[1]:"))
      assert_true(flat.contains("scores[2]:"))
      let tree = issue.format_tree()
      assert_true(tree.contains("├─") || tree.contains("└─"))
      let default_fmt = issue.format()
      assert_true(default_fmt.contains("at [\"scores\"][1]"))
      assert_true(issue.has_input())
    }
    Ok(_) => abort("expected accumulated errors")
  }

  // First mode stops at 1 leaf error
  match profile.decode_result(bad, errors=First) {
    Err(issue) => assert_eq(issue.flatten().length(), 1)
    Ok(_) => abort("expected fail-fast error")
  }

  // Exit, Option, asserts, disable_checks
  assert_true(profile.decode_option(bad) is None)
  assert_true(profile.decode_exit(bad).is_failure())
  let ok_json : Json = { "name": "Ada", "age": 30, "scores": [1, 2] }
  profile.asserts(ok_json)
  assert_true(profile.decode_exit(ok_json).is_success())
  assert_true(
    @Schema.Schema::int()
    .check(@Schema.is_positive())
    .decode_result(Json::number(-5.0), disable_checks=true)
    is Ok(-5),
  )
}

///|
test "property-based round-trip tests via @Testing.Gen and @Testing.check" {
  // Complex nested schema with checks, optional fields, defaults, transforms
  let record_schema = @Schema.Schema::struct5(
    @Schema.Field::required(
      "id",
      @Schema.Schema::string().check(@Schema.is_uuid()),
    ),
    @Schema.Field::required(
      "email",
      @Schema.Schema::string().check(@Schema.is_email()),
    ),
    @Schema.Field::required(
      "age",
      @Schema.Schema::int().check(@Schema.is_between(minimum=0, maximum=120)),
    ),
    @Schema.Field::optional("timeout", @Schema.Schema::duration()),
    @Schema.Field::with_default(
      "limit",
      @Schema.Schema::byte_size(),
      @Data.ByteSize::kib(4L),
    ),
    build=(a, b, c, d, e) => (a, b, c, d, e),
    deconstruct=t => t,
  )

  let report = @Testing.check(
    gen_from_schema(record_schema),
    value => {
      match record_schema.encode_result(value) {
        Err(_) => false
        Ok(json) =>
          match record_schema.decode_result(json) {
            Err(_) => false
            Ok(decoded) => decoded == value && record_schema.is_valid(decoded)
          }
      }
    },
    runs=60,
    seed=20261201UL,
  )
  assert_true(report.is_passed())

  // Deterministic sample reproducibility
  let s1 = @Schema.Schema::string()
    .check(@Schema.is_between_length(4, 12))
    .check(@Schema.is_ascii())
    .sample(seed=99UL, count=10)
  let s2 = @Schema.Schema::string()
    .check(@Schema.is_between_length(4, 12))
    .check(@Schema.is_ascii())
    .sample(seed=99UL, count=10)
  assert_eq(s1, s2)

  // Round-trip on binary & string transforms
  let bytes_report = @Testing.check(
    gen_from_schema(@Schema.Schema::bytes_from_base64()),
    b => {
      let s = @Schema.Schema::bytes_from_base64()
      s.decode_result(s.encode_result(b).unwrap()) == Ok(b)
    },
    runs=40,
    seed=7UL,
  )
  assert_true(bytes_report.is_passed())

  // Round-trip on tagged union via @Testing.check
  let shape_circle = @Schema.Schema::tagged_struct(
    "circle",
    @Schema.Fields::one(
      @Schema.Field::required(
        "r",
        @Schema.Schema::double().check(
          @Schema.is_between(minimum=0.5, maximum=100.0),
        ),
      ),
    ),
  ).variant(r => Shape::Circle(r), s => {
    match s {
      Circle(r) => Some(r)
      _ => None
    }
  })
  let shape_rect = @Schema.Schema::tagged_struct(
    "rect",
    @Schema.Fields::one(
      @Schema.Field::required(
        "w",
        @Schema.Schema::double().check(
          @Schema.is_between(minimum=1.0, maximum=50.0),
        ),
      ),
    ).and_field(
      @Schema.Field::required(
        "h",
        @Schema.Schema::double().check(
          @Schema.is_between(minimum=1.0, maximum=50.0),
        ),
      ),
    ),
  ).variant(p => Shape::Rect(p.0, p.1), s => {
    match s {
      Rect(w, h) => Some((w, h))
      _ => None
    }
  })
  let shape_schema = @Schema.Schema::tagged_union([
    ("circle", shape_circle),
    ("rect", shape_rect),
  ])
  let shape_report = @Testing.check(
    gen_from_schema(shape_schema),
    sh => {
      match shape_schema.encode_result(sh) {
        Ok(j) => shape_schema.decode_result(j) == Ok(sh)
        Err(_) => false
      }
    },
    runs=50,
    seed=12345UL,
  )
  assert_true(shape_report.is_passed())
}

///|
test "additional checks, filter groups, annotations, validate, 9-field Fields, declare_" {
  // make_filter_group & Check::annotate / expected / run
  let password_check = @Schema.make_filter_group(
    [@Schema.is_min_length(8), @Schema.is_trimmed(), @Schema.is_ascii()],
    expected="a strong ASCII password",
  ).annotate(message="weak password")
  assert_eq(password_check.expected(), "a strong ASCII password")
  assert_true(password_check.run("goodpass123") is None)
  assert_true(password_check.run("short") is Some(_))

  // String & numeric specialized checks
  assert_true(
    @Schema.Schema::string()
    .check(@Schema.is_guid())
    .is_(Json::string("01234567-89ab-cdef-0123-456789abcdef")),
  )
  assert_true(
    @Schema.Schema::string()
    .check(@Schema.is_ulid())
    .is_(Json::string("01ARZ3NDEKTSV4RRFFQ69G5FAV")),
  )
  assert_true(
    @Schema.Schema::string()
    .check(@Schema.is_time())
    .is_(Json::string("09:15:30.250")),
  )
  assert_true(
    @Schema.Schema::string()
    .check(@Schema.is_capitalized())
    .is_(Json::string("Hello")),
  )
  assert_true(
    @Schema.Schema::string()
    .check(@Schema.is_uncapitalized())
    .is_(Json::string("hello")),
  )
  assert_true(
    @Schema.Schema::string()
    .check(@Schema.is_uppercased())
    .is_(Json::string("HELLO")),
  )
  assert_true(
    @Schema.Schema::string()
    .check(@Schema.is_between_code_points(2, 4))
    .is_(Json::string("日本語")),
  )
  assert_true(
    @Schema.Schema::double()
    .check(@Schema.is_int())
    .check(@Schema.is_int32())
    .check(@Schema.is_uint32())
    .is_(Json::number(42.0)),
  )
  assert_false(
    @Schema.Schema::double().check(@Schema.is_uint32()).is_(Json::number(-1.0)),
  )

  // Annotations & custom message
  let annotated = @Schema.Schema::int().annotate(
    title="Count",
    description="Item count",
    identifier="ItemCount",
    examples=[1, 2],
    default=0,
    message="must be an integer count",
  )
  let ann = annotated.annotations()
  assert_eq(ann.title, Some("Count"))
  assert_eq(ann.identifier, Some("ItemCount"))
  assert_eq(ann.examples.length(), 2)
  assert_eq(ann.default, Some(Json::number(0.0)))
  assert_eq(annotated.expected(), "ItemCount")
  match annotated.decode_result(Json::string("nope")) {
    Err(issue) => assert_eq(issue.format(), "must be an integer count")
    Ok(_) => abort("expected custom message error")
  }

  // Optional field omits key when None, encode_json_string with indent
  let opt_struct = @Schema.Schema::struct2(
    @Schema.Field::required("a", @Schema.Schema::int()),
    @Schema.Field::optional("b", @Schema.Schema::string()),
    build=(a, b) => (a, b),
    deconstruct=p => p,
  )
  assert_eq(opt_struct.encode((1, None)), { "a": 1 })
  let pretty = opt_struct.encode_json_string((1, Some("x")), indent=2)
  assert_true(pretty.contains("\n"))

  // Arbitrary 9-field object via Fields::both
  let f1_4 = @Schema.Fields::one(
      @Schema.Field::required("k1", @Schema.Schema::int()),
    )
    .and_field(@Schema.Field::required("k2", @Schema.Schema::int()))
    .and_field(@Schema.Field::required("k3", @Schema.Schema::int()))
    .and_field(@Schema.Field::required("k4", @Schema.Schema::int()))
    .map(build=p => p.0.0.0 + p.0.0.1 + p.0.1 + p.1, deconstruct=n => {
      (((n, 0), 0), 0)
    })
  let f5_9 = @Schema.Fields::one(
      @Schema.Field::required("k5", @Schema.Schema::int()),
    )
    .and_field(@Schema.Field::required("k6", @Schema.Schema::int()))
    .and_field(@Schema.Field::required("k7", @Schema.Schema::int()))
    .and_field(@Schema.Field::required("k8", @Schema.Schema::int()))
    .and_field(@Schema.Field::required("k9", @Schema.Schema::int()))
    .map(build=p => p.0.0.0.0 + p.0.0.0.1 + p.0.0.1 + p.0.1 + p.1, deconstruct=n => {
      ((((n, 0), 0), 0), 0)
    })
  let nine = @Schema.Schema::object(
    f1_4.both(f5_9).map(build=p => p.0 + p.1, deconstruct=n => (n, 0)),
  )
  assert_eq(
    nine.decode({
      "k1": 1,
      "k2": 2,
      "k3": 3,
      "k4": 4,
      "k5": 5,
      "k6": 6,
      "k7": 7,
      "k8": 8,
      "k9": 9,
    }),
    45,
  )

  // Custom declare_ with explicit json_schema
  let custom = @Schema.Schema::declare_(
    decode=j => {
      match j {
        String(s) if s.has_prefix("ok:") => s
        _ => fail("must start with ok:")
      }
    },
    encode=s => Json::string(s),
    expected="ok-prefixed string",
    json_schema={ "type": "string", "pattern": "^ok:" },
  )
  assert_eq(custom.decode(Json::string("ok:1")), "ok:1")
  assert_true(custom.decode_result(Json::string("bad")) is Err(_))
}

///|
test "is_string_symbol matches Effect isStringSymbol" {
  let s = @Schema.Schema::string().check(@Schema.is_string_symbol())
  assert_eq(s.decode(Json::string("Symbol()")), "Symbol()")
  assert_eq(
    s.decode(Json::string("Symbol(description)")),
    "Symbol(description)",
  )
  assert_eq(s.decode(Json::string("Symbol(a)(b)")), "Symbol(a)(b)")
  assert_true(s.decode_result(Json::string("Symbol(")) is Err(_))
  assert_true(s.decode_result(Json::string("symbol(x)")) is Err(_))
  assert_true(s.decode_result(Json::string("Symbol(foo)bar")) is Err(_))
  match s.to_json_schema() {
    Object(m) =>
      match m.get("pattern") {
        Some(String(p)) => assert_eq(p, "^Symbol\\(([\\s\\S]*)\\)$")
        _ => abort("expected pattern")
      }
    _ => abort("expected object")
  }
  match s.decode_result(Json::string("nope")) {
    Err(err) =>
      assert_true(err.format().contains("a string representing a symbol"))
    Ok(_) => abort("expected failure")
  }
}
