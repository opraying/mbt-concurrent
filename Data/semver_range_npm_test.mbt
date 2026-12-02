///|
fn sva_v(s : String) -> @Data.SemVer {
  @Data.SemVer::parse(s).unwrap()
}

///|
fn sva_r(s : String) -> @Data.SemVerRange {
  match @Data.SemVerRange::parse(s) {
    Some(r) => r
    None => abort("range should parse: " + s)
  }
}

///|
test "SemVerRange partial versions and X-ranges follow node-semver desugaring" {
  // (range, matching versions, non-matching versions)
  let cases : Array[(String, Array[String], Array[String])] = [
    ("1", ["1.0.0", "1.9.9"], ["0.9.9", "2.0.0", "1.2.0-alpha"]),
    ("1.x", ["1.0.0", "1.5.3"], ["2.0.0", "0.1.0"]),
    ("1.2.*", ["1.2.0", "1.2.99"], ["1.3.0", "1.1.9"]),
    ("1.X.x", ["1.0.0", "1.99.0"], ["2.0.0"]),
    // `x` is the same as `*` (SemVerRange::any), which keeps matching pre-releases
    ("x", ["0.0.0", "99.0.0", "1.0.0-rc.1"], []),
    (">=1.2", ["1.2.0", "5.0.0"], ["1.1.9", "1.2.0-beta"]),
    (">1.2", ["1.3.0"], ["1.2.9", "1.2.0"]),
    ("<1.2", ["1.1.9", "0.0.1"], ["1.2.0", "1.2.0-alpha"]),
    ("<=1.2", ["1.2.9", "0.0.0"], ["1.3.0", "1.3.0-0"]),
    ("<=1", ["1.99.99"], ["2.0.0"]),
    (">1", ["2.0.0"], ["1.99.99"]),
    ("<*", [], ["0.0.0", "1.0.0"]),
    (">*", [], ["0.0.0", "1.0.0"]),
    (">=*", ["0.0.0", "3.4.5"], []),
    ("^1.2", ["1.2.0", "1.9.0"], ["2.0.0", "1.1.0"]),
    ("^0.1", ["0.1.0", "0.1.9"], ["0.2.0", "0.0.9"]),
    ("^0", ["0.0.0", "0.9.9"], ["1.0.0"]),
    ("~1", ["1.0.0", "1.9.9"], ["2.0.0"]),
    ("~1.2", ["1.2.0", "1.2.9"], ["1.3.0"]),
    ("v1.2", ["1.2.0"], ["1.3.0"]),
    (">=1.2 <2", ["1.2.0", "1.99.0"], ["2.0.0", "1.1.0"]),
    ("1 || 3.x", ["1.4.0", "3.0.1"], ["2.0.0", "4.0.0"]),
    // a pre-release only matches when a bound has a pre-release on the same core
    (">=1.2.3-beta.1 <2", ["1.2.3-beta.2", "1.5.0"], ["1.5.0-rc.1"]),
  ]
  for c in cases {
    let range = sva_r(c.0)
    for s in c.1 {
      if !range.matches(sva_v(s)) {
        fail("\{c.0} should match \{s}")
      }
    }
    for s in c.2 {
      if range.matches(sva_v(s)) {
        fail("\{c.0} should not match \{s}")
      }
    }
    // canonical format round-trips
    assert_eq(@Data.SemVerRange::parse(range.format()), Some(range))
  }
  assert_eq(sva_r("1.x").format(), "1")
  assert_eq(sva_r(">=1.2.*").format(), ">=1.2")
  assert_eq(sva_r("x").format(), "*")
  assert_eq(sva_r("^1.2").format(), "^1.2")
}

///|
test "SemVerRange hyphen ranges" {
  let cases : Array[(String, Array[String], Array[String])] = [
    (
      "1.2.3 - 2.3.4",
      ["1.2.3", "2.3.4", "2.0.0"],
      ["1.2.2", "2.3.5", "2.3.4-rc"],
    ),
    ("1.2 - 2", ["1.2.0", "2.9.9"], ["1.1.9", "3.0.0"]),
    ("1.2.3 - 2.3", ["2.3.9"], ["2.4.0"]),
    ("* - 2", ["0.0.0", "2.5.0"], ["3.0.0"]),
    ("1.2.3-alpha - 1.2.4", ["1.2.3-beta", "1.2.4"], ["1.2.4-rc", "1.2.3-0"]),
  ]
  for c in cases {
    let range = sva_r(c.0)
    for s in c.1 {
      if !range.matches(sva_v(s)) {
        fail("\{c.0} should match \{s}")
      }
    }
    for s in c.2 {
      if range.matches(sva_v(s)) {
        fail("\{c.0} should not match \{s}")
      }
    }
    assert_eq(@Data.SemVerRange::parse(range.format()), Some(range))
  }
  assert_eq(sva_r("1.2  -  2").format(), "1.2 - 2")
}

///|
test "SemVerRange rejects malformed partials" {
  for
    bad in [
      "1.x.2", "1.2.3.4", "01", "1.02", "1.a", "1.2-beta", "1.2+build", "-", "1 -",
      "1 - ", "a - 2", "v", ">=v", "^x.1", "99999999999",
    ] {
    if @Data.SemVerRange::parse(bad) is Some(r) {
      fail("should reject " + bad + ", parsed as " + r.format())
    }
  }
}

///|
test "property: full-version ranges keep their existing semantics" {
  // A clause made only of full versions is evaluated exactly as before the npm
  // partial syntax was added: compare with the comparator constructors.
  let gen = @Testing.Gen::zip3(
    @Testing.Gen::int_between(0, 3),
    @Testing.Gen::int_between(0, 3),
    @Testing.Gen::int_between(0, 3),
  )
  let report = @Testing.check(
    @Testing.Gen::zip(gen, gen),
    p => {
      let (a, b) = p
      let va = sva_v("\{a.0}.\{a.1}.\{a.2}")
      let vb = sva_v("\{b.0}.\{b.1}.\{b.2}")
      let ab = va.compare(vb)
      sva_r(">=" + va.format()).matches(vb) == (ab <= 0) &&
      sva_r("<" + va.format()).matches(vb) == (ab > 0) &&
      sva_r(va.format()).matches(vb) == (ab == 0) &&
      sva_r("^" + va.format()) == @Data.SemVerRange::caret(va) &&
      // the partial X-range "a.b" agrees with ">=a.b.0 <a.(b+1).0" on releases
      sva_r("\{a.0}.\{a.1}").matches(vb) == (b.0 == a.0 && b.1 == a.1)
    },
    runs=300,
  )
  assert_true(report.is_passed())
}
