///|
// SemVerRange pre-release matching follows node-semver exactly as Effect's
// SemVerRange does. Vectors were recorded by running Effect 4.1.7
// (`SemVerRange.matches(range, version)` and `{ includePrerelease: true }`).

///|
fn svpre_v(s : String) -> @Data.SemVer {
  @Data.SemVer::parse(s).unwrap()
}

///|
fn svpre_r(s : String) -> @Data.SemVerRange {
  match @Data.SemVerRange::parse(s) {
    Some(r) => r
    None => abort("range should parse: " + s)
  }
}

///|
test "SemVerRange pre-release rule matches Effect vectors" {
  // (range, version, matches, matches with include_prerelease)
  let cases : Array[(String, String, Bool, Bool)] = [
    (">=1.2.3", "1.2.4-beta", false, true),
    (">=1.2.3-alpha", "1.2.3-beta", true, true),
    (">=1.2.3-alpha <1.3.0", "1.2.3-beta", true, true),
    (">=1.2.3-alpha <1.3.0", "1.2.4-beta", false, true),
    ("*", "1.0.0-rc.1", false, true),
    ("", "1.0.0-rc.1", false, true),
    ("", "1.0.0", true, true),
    ("  ", "2.0.0", true, true),
    ("^1.2.3-beta.2", "1.2.3-beta.4", true, true),
    ("^1.2.3-beta.2", "1.2.4-beta.2", false, true),
    ("^1.2.3-beta.2", "1.9.0", true, true),
    ("~1.2.3-beta.2", "1.2.3-beta.4", true, true),
    ("~1.2.3-beta.2", "1.2.4-beta.2", false, true),
    ("~1.2.3-beta.2", "1.2.9", true, true),
    ("~1.2.3-beta.2", "1.3.0", false, false),
    ("1.2.3-alpha - 2.0.0", "1.2.3-beta", true, true),
    ("1.2.3-alpha - 2.0.0", "1.5.0-beta", false, true),
    ("1.2.3 - 2.0.0-rc.1", "2.0.0-beta", true, true),
    ("1.2.3 - 2.0.0-rc.1", "2.0.0-rc.2", false, false),
    ("1.2.3 - 2", "2.5.0-beta", false, true),
    ("1.2.3 - 2.3.4", "1.2.3-beta", false, true),
    ("1.x", "1.5.0-beta", false, true),
    ("1.2.x", "1.2.3-alpha", false, true),
    ("x", "1.0.0-0", false, true),
    ("^1.2.3 || >=2.0.0-rc.1", "2.0.0-rc.2", true, true),
    ("^1.2.3 || >=2.0.0-rc.1", "2.1.0-rc.1", false, true),
    ("* || 1.2.3-rc.1", "1.2.3-rc.1", true, true),
    ("<2.0.0", "2.0.0-rc.1", false, true),
    ("<2.0.0", "1.9.0-rc.1", false, true),
    ("<=1.2.3", "1.2.3-rc.1", false, true),
    ("1.2.3-rc.1", "1.2.3-rc.1", true, true),
    ("=1.2.3-rc.1", "1.2.3-rc.2", false, false),
    (">1.2.3-rc.1", "1.2.3-rc.2", true, true),
    (">1.2.3-rc.1", "1.2.4-rc.1", false, true),
    ("<1.2.3-rc.2", "1.2.3-rc.1", true, true),
    (">=1.0.0 <=2.0.0", "1.5.0-rc.1", false, true),
    (">=1.0.0-rc.1 <=2.0.0", "1.0.0", true, true),
  ]
  for c in cases {
    let (range, version, expected, expected_incl) = c
    let r = svpre_r(range)
    let v = svpre_v(version)
    if r.matches(v) != expected {
      fail("\{range.escape()} vs \{version}: expected \{expected}")
    }
    if r.matches(v, include_prerelease=true) != expected_incl {
      fail(
        "\{range.escape()} vs \{version} (include_prerelease): expected \{expected_incl}",
      )
    }
  }
}

///|
test "SemVerRange constructors apply the pre-release rule" {
  let rc = svpre_v("1.5.0-rc.1")
  assert_false(@Data.SemVerRange::any().matches(svpre_v("1.0.0-rc.1")))
  assert_true(
    @Data.SemVerRange::any().matches(
      svpre_v("1.0.0-rc.1"),
      include_prerelease=true,
    ),
  )
  let between = @Data.SemVerRange::between(
    minimum=svpre_v("1.0.0"),
    maximum=svpre_v("2.0.0"),
  )
  assert_eq(between.format(), ">=1.0.0 <=2.0.0")
  assert_false(between.matches(rc))
  assert_true(between.matches(rc, include_prerelease=true))
  let caret = @Data.SemVerRange::caret(svpre_v("1.2.3-beta.1"))
  assert_true(caret.matches(svpre_v("1.2.3-beta.2")))
  assert_false(caret.matches(svpre_v("1.3.0-rc.1")))
  assert_true(caret.matches(svpre_v("1.3.0-rc.1"), include_prerelease=true))
  assert_false(
    @Data.SemVerRange::greater_than_or_equal_to(svpre_v("1.2.3")).matches(
      svpre_v("1.2.4-beta"),
    ),
  )
  assert_true(
    @Data.SemVerRange::less_than(svpre_v("1.2.3-rc.2")).matches(
      svpre_v("1.2.3-rc.1"),
    ),
  )
}

///|
test "SemVerRange max/min satisfying honour include_prerelease" {
  let versions = ["1.2.0", "1.4.1", "2.0.0", "1.5.0-rc.1", "1.2.0-beta"].map(
    svpre_v,
  )
  let range = svpre_r("^1.2.0")
  // Effect: maxSatisfying("^1.2.0", ...) is 1.4.1, and 1.5.0-rc.1 with includePrerelease.
  assert_eq(range.max_satisfying(versions[:]), Some(svpre_v("1.4.1")))
  assert_eq(
    range.max_satisfying(versions[:], include_prerelease=true),
    Some(svpre_v("1.5.0-rc.1")),
  )
  assert_eq(range.min_satisfying(versions[:]), Some(svpre_v("1.2.0")))
  // `^1.2.0` lower bound is a full version, so 1.2.0-beta stays below it.
  assert_eq(
    range.min_satisfying(versions[:], include_prerelease=true),
    Some(svpre_v("1.2.0")),
  )
  // A wildcard lower bound is lowered to admit pre-releases.
  assert_eq(
    svpre_r("^1.2").min_satisfying(versions[:], include_prerelease=true),
    Some(svpre_v("1.2.0-beta")),
  )
  assert_eq(svpre_r("^1.2").min_satisfying(versions[:]), Some(svpre_v("1.2.0")))
}

///|
test "SemVerRange empty or blank input reads as *" {
  for s in ["", "  ", "\t", " \n "] {
    assert_eq(@Data.SemVerRange::parse(s), Some(@Data.SemVerRange::any()))
  }
  assert_eq(svpre_r("").format(), "*")
  assert_eq(@Data.SemVerRange::parse("1.2.3 || "), None)
  assert_eq(@Data.SemVerRange::parse(" || 1.2.3"), None)
}
