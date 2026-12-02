///|
#derive(Eq)
priv struct OpticAddress {
  street : String
  city : String
}

///|
#derive(Eq)
priv struct OpticPerson {
  name : String
  address : OpticAddress
  tags : Array[String]
  scores : Map[String, Int32]
  nickname : String?
}

///|
#derive(Eq)
priv enum OpticShape {
  Circle(Int32)
  Rect(Int32, Int32)
}

///|
fn optic_alice() -> OpticPerson {
  {
    name: "Alice",
    address: { street: "1 Main St", city: "Paris", },
    tags: ["a", "b"],
    scores: { "math": 90, "art": 70 },
    nickname: Some("Al"),
  }
}

///|
fn optic_address() -> @Data.Lens[OpticPerson, OpticAddress] {
  @Data.Lens::make(p => p.address, (p, address) => { ..p, address, })
}

///|
fn optic_city() -> @Data.Lens[OpticAddress, String] {
  @Data.Lens::make(a => a.city, (a, city) => { ..a, city, })
}

///|
fn optic_tags() -> @Data.Lens[OpticPerson, Array[String]] {
  @Data.Lens::make(p => p.tags, (p, tags) => { ..p, tags, })
}

///|
fn optic_scores() -> @Data.Lens[OpticPerson, Map[String, Int32]] {
  @Data.Lens::make(p => p.scores, (p, scores) => { ..p, scores, })
}

///|
fn optic_nickname() -> @Data.Lens[OpticPerson, String?] {
  @Data.Lens::make(p => p.nickname, (p, nickname) => { ..p, nickname, })
}

///|
fn optic_circle() -> @Data.Prism[OpticShape, Int32] {
  @Data.Prism::from_option(
    s => {
      match s {
        Circle(r) => Some(r)
        _ => None
      }
    },
    r => Circle(r),
    expected="a Circle",
  )
}

///|
test "Lens: get, replace, modify, compose leave the source untouched" {
  let alice = optic_alice()
  let city = optic_address().compose(optic_city())
  assert_eq(city.get(alice), "Paris")
  let moved = city.replace(alice, "Rome")
  assert_eq(city.get(moved), "Rome")
  assert_eq(moved.address.street, "1 Main St")
  assert_eq(moved.name, "Alice")
  assert_eq(alice.address.city, "Paris")
  let shouted = city.modify(alice, c => c.to_upper())
  assert_eq(shouted.address.city, "PARIS")
  assert_true(city.replace(alice, "Paris") == alice)
}

///|
test "Iso: id, make, reverse, compose, entries, conversions" {
  let id : @Data.Iso[Int32, Int32] = @Data.Iso::id()
  assert_eq(id.get(5), 5)
  assert_eq(id.set(6), 6)
  assert_eq(id.modify(5, n => n + 1), 6)

  let parse_int = fn(s : String) -> Int32 {
    let mut neg = false
    let mut i = 0
    let mut acc = 0
    let chars = s.to_array()
    if chars.length() > 0 && chars[0] == '-' {
      neg = true
      i = 1
    }
    while i < chars.length() {
      let c = chars[i]
      if c < '0' || c > '9' {
        return 0
      }
      acc = acc * 10 + (c.to_int() - '0'.to_int())
      i += 1
    }
    if neg {
      -acc
    } else {
      acc
    }
  }
  let celsius_to_tenths : @Data.Iso[Int32, Int32] = @Data.Iso::make(
    c => c * 10,
    t => t / 10,
  )
  let as_string : @Data.Iso[Int32, String] = @Data.Iso::make(
    n => n.to_string(),
    parse_int,
  )
  let both = celsius_to_tenths.compose(as_string)
  assert_eq(both.get(21), "210")
  assert_eq(both.set("350"), 35)
  assert_eq(both.replace(999, "350"), 35)
  assert_eq(both.modify(21, s => s + "0"), 210)
  assert_eq(both.reverse().get("350"), 35)
  assert_eq(both.reverse().set(21), "210")

  let entries : @Data.Iso[Map[String, Int32], Array[(String, Int32)]] = @Data.Iso::entries()
  assert_eq(entries.get({ "a": 1, "b": 2 }), [("a", 1), ("b", 2)])
  assert_eq(entries.set([("x", 1), ("y", 2), ("x", 3)]), { "x": 3, "y": 2 })
  let source = { "a": 1, "b": 2 }
  let bumped = entries.modify(source, kvs => {
    kvs.map(kv => (kv.0 + "!", kv.1 + 1))
  })
  assert_eq(bumped, { "a!": 2, "b!": 3 })
  assert_eq(source, { "a": 1, "b": 2 })

  assert_eq(celsius_to_tenths.to_lens().get(3), 30)
  assert_eq(celsius_to_tenths.to_lens().replace(0, 70), 7)
  assert_eq(celsius_to_tenths.to_prism().get_option(3), Some(30))
  assert_eq(celsius_to_tenths.to_prism().set(70), 7)
  assert_eq(celsius_to_tenths.to_optional().get_option(3), Some(30))
  assert_eq(celsius_to_tenths.to_optional().replace(0, 70), 7)
}

///|
test "Prism: enum variants, from_predicate, some/none/success/failure" {
  let circle = optic_circle()
  assert_eq(circle.get_option(Circle(3)), Some(3))
  assert_eq(circle.get_option(Rect(1, 2)), None)
  assert_eq(circle.get(Circle(3)), 3)
  let err = try {
    ignore(circle.get(Rect(1, 2)))
    "no error"
  } catch {
    e => e.to_string()
  }
  assert_eq(err, "Expected a Circle")
  assert_true(circle.set(4) == Circle(4))
  // modify only touches the matching case
  assert_true(circle.modify(Circle(3), r => r * 2) == Circle(6))
  assert_true(circle.modify(Rect(1, 2), r => r * 2) == Rect(1, 2))
  // replace on a prism is source-free (Effect semantics)
  assert_true(circle.replace(Rect(1, 2), 9) == Circle(9))

  let positive : @Data.Prism[Int32, Int32] = @Data.Prism::from_predicate(
    n => n > 0,
    expected="a positive number",
  )
  assert_eq(positive.get_option(3), Some(3))
  assert_eq(positive.get_option(-3), None)
  assert_eq(positive.modify(-3, n => n + 100), -3)
  assert_eq(positive.modify(3, n => n + 100), 103)
  assert_eq(positive.set(-1), -1)
  let big_circle = circle.compose(positive)
  assert_eq(big_circle.get_option(Circle(2)), Some(2))
  assert_eq(big_circle.get_option(Circle(-2)), None)
  assert_eq(big_circle.get_option(Rect(2, 2)), None)
  assert_true(big_circle.set(8) == Circle(8))

  let some : @Data.Prism[Int32?, Int32] = @Data.Prism::some()
  assert_eq(some.get_option(Some(1)), Some(1))
  assert_eq(some.get_option(None), None)
  assert_eq(some.set(2), Some(2))
  assert_eq(some.modify(None, n => n + 1), None)
  assert_eq(some.modify(Some(1), n => n + 1), Some(2))
  let none : @Data.Prism[Int32?, Unit] = @Data.Prism::none()
  assert_eq(none.get_option(None), Some(()))
  assert_eq(none.get_option(Some(1)), None)
  assert_eq(none.set(()), None)
  let ok : @Data.Prism[Result[Int32, String], Int32] = @Data.Prism::success()
  assert_eq(ok.get_option(Ok(1)), Some(1))
  assert_eq(ok.get_option(Err("e")), None)
  assert_eq(ok.set(2), Ok(2))
  assert_eq(ok.modify(Err("e"), n => n + 1), Err("e"))
  let failure : @Data.Prism[Result[Int32, String], String] = @Data.Prism::failure()
  assert_eq(failure.get_option(Err("e")), Some("e"))
  assert_eq(failure.get_option(Ok(1)), None)
  assert_eq(failure.set("boom"), Err("boom"))
  assert_eq(failure.modify(Err("e"), e => e + "!"), Err("e!"))
}

///|
test "Optional: map keys, array indices, optional_key, mixed composition" {
  let alice = optic_alice()
  let math : @Data.Optional[OpticPerson, Int32] = optic_scores().compose_optional(
    @Data.Optional::at("math"),
  )
  assert_eq(math.get_option(alice), Some(90))
  assert_eq(math.get(alice), 90)
  let better = math.modify(alice, n => n + 5)
  assert_eq(better.scores, { "math": 95, "art": 70 })
  assert_eq(alice.scores, { "math": 90, "art": 70 })

  // absent key: get fails, replace/modify are no-ops, try_replace raises
  let physics : @Data.Optional[OpticPerson, Int32] = optic_scores().compose_optional(
    @Data.Optional::at("physics"),
  )
  assert_eq(physics.get_option(alice), None)
  assert_true(physics.replace(alice, 1) == alice)
  assert_true(physics.modify(alice, n => n + 1) == alice)
  let err = try {
    ignore(physics.try_replace(alice, 1))
    "no error"
  } catch {
    e => e.to_string()
  }
  assert_eq(err, "Missing key physics")
  assert_eq(
    (physics.try_replace(alice, 1) catch {
      e => {
        ignore(e)
        alice
      }
    }).scores.length(),
    2,
  )
  let ok = math.try_replace(alice, 1)
  assert_eq(ok.scores.get("math"), Some(1))

  // array index
  let second_tag : @Data.Optional[OpticPerson, String] = optic_tags().compose_optional(
    @Data.Optional::index(1),
  )
  assert_eq(second_tag.get_option(alice), Some("b"))
  assert_eq(second_tag.replace(alice, "z").tags, ["a", "z"])
  assert_eq(alice.tags, ["a", "b"])
  let tenth : @Data.Optional[Array[Int32], Int32] = @Data.Optional::index(10)
  assert_eq(tenth.get_option([1, 2]), None)
  assert_eq(tenth.replace([1, 2], 5), [1, 2])
  let negative : @Data.Optional[Array[Int32], Int32] = @Data.Optional::index(-1)
  assert_eq(negative.get_option([1, 2]), None)
  assert_eq(
    try {
      ignore(negative.get([1]))
      ""
    } catch {
      e => e.to_string()
    },
    "Missing key -1",
  )

  // optional_key: insert, overwrite, remove
  let art : @Data.Lens[OpticPerson, Int32?] = optic_scores().compose(
    @Data.Lens::optional_key("art"),
  )
  assert_eq(art.get(alice), Some(70))
  assert_eq(art.replace(alice, None).scores, { "math": 90 })
  assert_eq(art.replace(alice, Some(71)).scores, { "math": 90, "art": 71 })
  let music : @Data.Lens[OpticPerson, Int32?] = optic_scores().compose(
    @Data.Lens::optional_key("music"),
  )
  assert_eq(music.get(alice), None)
  assert_eq(music.replace(alice, Some(1)).scores.get("music"), Some(1))
  assert_eq(music.replace(alice, None).scores, alice.scores)
  assert_eq(alice.scores, { "math": 90, "art": 70 })

  // lens + prism: replacing through a non-matching case is a no-op
  let nick : @Data.Optional[OpticPerson, String] = optic_nickname().compose_prism(
    @Data.Prism::some(),
  )
  assert_eq(nick.get_option(alice), Some("Al"))
  assert_eq(nick.replace(alice, "Ally").nickname, Some("Ally"))
  let anonymous = { ..alice, nickname: None, }
  assert_eq(nick.get_option(anonymous), None)
  assert_eq(nick.replace(anonymous, "Ally").nickname, None)
  assert_eq(nick.modify(anonymous, s => s + "!").nickname, None)

  // prism + lens, prism + optional, optional + lens, optional + prism
  let some_person : @Data.Prism[OpticPerson?, OpticPerson] = @Data.Prism::some()
  let some_city = some_person.compose_lens(
    optic_address().compose(optic_city()),
  )
  assert_eq(some_city.get_option(Some(alice)), Some("Paris"))
  assert_eq(some_city.get_option(None), None)
  assert_eq(
    some_city.replace(Some(alice), "Oslo").map(p => p.address.city),
    Some("Oslo"),
  )
  assert_true(some_city.replace(None, "Oslo") is None)
  let some_math = some_person.compose_optional(math)
  assert_eq(some_math.get_option(Some(alice)), Some(90))
  assert_true(some_math.replace(None, 1) is None)
  let first_city : @Data.Optional[Array[OpticAddress], String] = @Data.Optional::index(
    0,
  ).compose_lens(optic_city())
  assert_eq(first_city.get_option([alice.address]), Some("Paris"))
  assert_eq(first_city.get_option([]), None)
  assert_eq(first_city.replace([alice.address], "Bern")[0].city, "Bern")
  let first_circle : @Data.Optional[Array[OpticShape], Int32] = @Data.Optional::index(
    0,
  ).compose_prism(optic_circle())
  assert_eq(first_circle.get_option([Circle(1), Rect(1, 1)]), Some(1))
  assert_eq(first_circle.get_option([Rect(1, 1)]), None)
  assert_true(first_circle.replace([Rect(1, 1)], 5) == [Rect(1, 1)])
  assert_true(first_circle.replace([Circle(1)], 5) == [Circle(5)])

  // Optional::make with raising closures
  let head : @Data.Optional[Array[Int32], Int32] = @Data.Optional::make(
    xs => {
      if xs.length() > 0 {
        xs[0]
      } else {
        raise @Data.OpticError::Mismatch(expected="a non-empty array")
      }
    },
    (xs, x) => {
      if xs.length() > 0 {
        [x, ..xs[1:]]
      } else {
        raise @Data.OpticError::Mismatch(expected="a non-empty array")
      }
    },
  )
  assert_eq(head.get_option([1, 2]), Some(1))
  assert_eq(head.replace([1, 2], 9), [9, 2])
  assert_eq(head.replace([], 9), [])
  assert_eq(
    try {
      ignore(head.get([]))
      ""
    } catch {
      e => e.to_string()
    },
    "Expected a non-empty array",
  )
}

///|
test "Traversal: get_all, modify_all, each with length checks" {
  let alice = optic_alice()
  let tags : @Data.Traversal[OpticPerson, String] = @Data.Traversal::from_lens(
    optic_tags(),
  )
  assert_eq(tags.get_all(alice), ["a", "b"])
  assert_eq(tags.modify_all(alice, t => t.to_upper()).tags, ["A", "B"])
  assert_eq(alice.tags, ["a", "b"])
  // get_all returns a fresh array
  tags.get_all(alice).push("mutated")
  assert_eq(alice.tags, ["a", "b"])

  let shapes : @Data.Traversal[Array[OpticShape], OpticShape] = @Data.Traversal::array()
  let radii = shapes.each(optic_circle().to_optional())
  let scene = [Circle(1), Rect(2, 3), Circle(4)]
  assert_eq(radii.get_all(scene), [1, 4])
  assert_true(
    radii.modify_all(scene, r => r * 10) == [Circle(10), Rect(2, 3), Circle(40)],
  )
  assert_true(scene == [Circle(1), Rect(2, 3), Circle(4)])
  assert_true(
    radii.to_optional().replace(scene, [7, 8]) ==
    [Circle(7), Rect(2, 3), Circle(8)],
  )
  // wrong arity: no-op for replace, LengthMismatch for try_replace
  assert_true(radii.to_optional().replace(scene, [7]) == scene)
  let err = try {
    ignore(radii.to_optional().try_replace(scene, [7]))
    "no error"
  } catch {
    e => e.to_string()
  }
  assert_eq(err, "each: replacement length mismatch: 1 != 2")
  assert_eq(radii.get_all([]), [])
  assert_eq(radii.get_all([Rect(1, 1)]), [])

  // only positive radii, through a refinement
  let positive : @Data.Prism[Int32, Int32] = @Data.Prism::from_predicate(n => {
    n > 0
  })
  let positive_radii = radii.each(positive.to_optional())
  assert_eq(
    positive_radii.get_all([Circle(-1), Circle(2), Rect(0, 0), Circle(3)]),
    [2, 3],
  )
  assert_true(
    positive_radii.modify_all([Circle(-1), Circle(2), Rect(0, 0), Circle(3)], r => {
      r + 1
    }) ==
    [Circle(-1), Circle(3), Rect(0, 0), Circle(4)],
  )

  // traversal behind a failing optional: get_all is empty, modify_all is a no-op
  let first_row : @Data.Traversal[Array[Array[Int32]], Int32] = @Data.Traversal::from_optional(
    @Data.Optional::index(0),
  )
  assert_eq(first_row.get_all([[1, 2], [3]]), [1, 2])
  assert_eq(first_row.modify_all([[1, 2], [3]], n => n + 1), [[2, 3], [3]])
  assert_eq(first_row.get_all([]), [])
  assert_eq(first_row.modify_all([], n => n + 1), [])

  // inner replace failure is reported with the element index
  let fussy : @Data.Optional[Int32, Int32] = @Data.Optional::make(n => n, (
    _n,
    v,
  ) => {
    if v >= 0 {
      v
    } else {
      raise @Data.OpticError::Mismatch(expected="a non-negative value")
    }
  })
  let ints : @Data.Traversal[Array[Int32], Int32] = @Data.Traversal::array()
  let checked = ints.each(fussy).to_optional()
  assert_eq(checked.replace([1, 2, 3], [4, 5, 6]), [4, 5, 6])
  assert_eq(
    try {
      ignore(checked.try_replace([1, 2, 3], [4, -5, 6]))
      ""
    } catch {
      e => e.to_string()
    },
    "[1]: Expected a non-negative value",
  )
  assert_true(
    (try {
      ignore(checked.try_replace([1, 2, 3], [4, -5, 6]))
      None
    } catch {
      e => Some(e)
    }) ==
    Some(
      @Data.OpticError::AtIndex(
        index=1,
        cause=@Data.OpticError::Mismatch(expected="a non-negative value"),
      ),
    ),
  )
}

///|
test "Optic laws (property): lens get-replace / replace-get / replace-replace" {
  let pair = @Testing.Gen::int_between(-50, 50).zip(
    @Testing.Gen::ascii_string(max_len=5),
  )
  let first : @Data.Lens[(Int32, String), Int32] = @Data.Lens::make(p => p.0, (
    p,
    a,
  ) => (a, p.1))
  let nested : @Data.Lens[((Int32, String), Int32), Int32] = @Data.Lens::make(
    (p : ((Int32, String), Int32)) => p.0,
    (p, a) => (a, p.1),
  ).compose(first)
  let lens_laws = @Testing.check(
    @Testing.Gen::zip3(
      pair,
      @Testing.Gen::int_between(-50, 50),
      @Testing.Gen::int_between(-50, 50),
    ),
    t => {
      let (s, a, b) = t
      let outer = (s, 7)
      first.get(first.replace(s, a)) == a &&
      first.replace(s, first.get(s)) == s &&
      first.replace(first.replace(s, a), b) == first.replace(s, b) &&
      first.modify(s, x => x) == s &&
      nested.get(nested.replace(outer, a)) == a &&
      nested.replace(outer, nested.get(outer)) == outer &&
      nested.replace(nested.replace(outer, a), b) == nested.replace(outer, b)
    },
    runs=300,
    seed=61UL,
  )
  assert_true(lens_laws.is_passed())

  // optional_key is a lawful lens on maps
  let key : @Data.Lens[Map[String, Int32], Int32?] = @Data.Lens::optional_key(
    "k",
  )
  let entries : @Data.Iso[Map[String, Int32], Array[(String, Int32)]] = @Data.Iso::entries()
  let map_gen = @Testing.Gen::array_of(
    @Testing.Gen::one_of(["k", "x", "y"][:]).zip(
      @Testing.Gen::int_between(0, 9),
    ),
    max_len=4,
  ).map(kvs => entries.set(kvs))
  let key_laws = @Testing.check(
    map_gen.zip(@Testing.Gen::option_of(@Testing.Gen::int_between(0, 9))),
    t => {
      let (m, v) = t
      key.get(key.replace(m, v)) == v &&
      key.replace(m, key.get(m)) == m &&
      key.replace(key.replace(m, Some(99)), v) == key.replace(m, v) &&
      // iso round trip (entries are duplicate-free when read from a map)
      entries.set(entries.get(m)) == m &&
      entries.get(entries.set(entries.get(m))) == entries.get(m)
    },
    runs=300,
    seed=62UL,
  )
  assert_true(key_laws.is_passed())
}

///|
test "Optic laws (property): prism round trips and optional index laws" {
  let circle = optic_circle()
  let shape_gen : @Testing.Gen[OpticShape] = @Testing.Gen::int_between(-9, 9)
    .zip(@Testing.Gen::bool())
    .map(t => if t.1 { Circle(t.0) } else { Rect(t.0, t.0 + 1) })
  let prism_laws = @Testing.check(
    shape_gen.zip(@Testing.Gen::int_between(-9, 9)),
    t => {
      let (s, a) = t
      circle.get_option(circle.set(a)) == Some(a) &&
      (match circle.get_option(s) {
        Some(r) => circle.set(r) == s
        None => circle.modify(s, r => r + 1) == s
      }) &&
      circle.to_optional().get_option(s) == circle.get_option(s)
    },
    runs=300,
    seed=63UL,
  )
  assert_true(prism_laws.is_passed())

  let arrays = @Testing.Gen::array_of(
    @Testing.Gen::int_between(0, 99),
    max_len=6,
  )
  let index_laws = @Testing.check(
    @Testing.Gen::zip3(
      arrays,
      @Testing.Gen::int_between(-1, 7),
      @Testing.Gen::int_between(100, 200),
    ),
    t => {
      let (xs, i, a) = t
      let at : @Data.Optional[Array[Int32], Int32] = @Data.Optional::index(i)
      let before = xs.copy()
      let replaced = at.replace(xs, a)
      let in_range = i >= 0 && i < xs.length()
      xs == before &&
      replaced.length() == xs.length() &&
      (if in_range {
        at.get_option(replaced) == Some(a) &&
        at.replace(xs, xs[i]) == xs &&
        at.replace(replaced, 0) == at.replace(xs, 0)
      } else {
        at.get_option(xs) == None && replaced == xs
      })
    },
    runs=300,
    seed=64UL,
  )
  assert_true(index_laws.is_passed())

  // traversal: modify_all with identity is identity; get_all after modify_all maps
  let radii = @Data.Traversal::array().each(circle.to_optional())
  let traversal_laws = @Testing.check(
    @Testing.Gen::array_of(shape_gen, max_len=6),
    scene => {
      radii.modify_all(scene, r => r) == scene &&
      radii.get_all(radii.modify_all(scene, r => r + 1)) ==
      radii.get_all(scene).map(r => r + 1) &&
      radii.to_optional().replace(scene, radii.get_all(scene)) == scene
    },
    runs=200,
    seed=65UL,
  )
  assert_true(traversal_laws.is_passed())
}
