///|
fn[A] semver_must_pass(report : @Testing.CheckReport[A]) -> Unit raise {
  if !report.is_passed() {
    fail("property falsified")
  }
}

///|
fn semver_v(text : String) -> @Data.SemVer {
  @Data.SemVer::parse(text).unwrap()
}

///|
fn semver_strict_error(text : String) -> String? {
  try {
    ignore(@Data.SemVer::from_string(text))
    None
  } catch {
    @Data.SemVerError::InvalidSemVer(message) => Some(message)
  }
}

///|
fn semver_sign(n : Int32) -> Int32 {
  if n < 0 {
    -1
  } else if n > 0 {
    1
  } else {
    0
  }
}

///|
fn semver_is_numeric(id : String) -> Bool {
  for c in id {
    if c < '0' || c > '9' {
      return false
    }
  }
  !id.is_empty()
}

///|
fn semver_numeric_value(id : String) -> Int32 {
  let mut n = 0
  for c in id {
    n = n * 10 + (c.to_int() - 48)
  }
  n
}

///|
fn semver_ascii_compare(a : String, b : String) -> Int32 {
  let xs : Array[Char] = a.iter().collect()
  let ys : Array[Char] = b.iter().collect()
  let mut i = 0
  while i < xs.length() && i < ys.length() {
    if xs[i] != ys[i] {
      return xs[i].to_int().compare(ys[i].to_int())
    }
    i += 1
  }
  xs.length().compare(ys.length())
}

///|
/// Independent reference implementation of semver.org section 11 precedence.
fn semver_model_compare(a : @Data.SemVer, b : @Data.SemVer) -> Int32 {
  if a.major() != b.major() {
    return a.major().compare(b.major())
  }
  if a.minor() != b.minor() {
    return a.minor().compare(b.minor())
  }
  if a.patch() != b.patch() {
    return a.patch().compare(b.patch())
  }
  let pa = a.prerelease()
  let pb = b.prerelease()
  if pa.is_empty() || pb.is_empty() {
    // A version without pre-release identifiers has the higher precedence.
    return pb.length().compare(pa.length())
  }
  let mut i = 0
  while i < pa.length() && i < pb.length() {
    let x = pa[i]
    let y = pb[i]
    let c = match (semver_is_numeric(x), semver_is_numeric(y)) {
      (true, true) => semver_numeric_value(x).compare(semver_numeric_value(y))
      (true, false) => -1
      (false, true) => 1
      (false, false) => semver_ascii_compare(x, y)
    }
    if c != 0 {
      return c
    }
    i += 1
  }
  pa.length().compare(pb.length())
}

///|
fn semver_gen() -> @Testing.Gen[@Data.SemVer] {
  let component = @Testing.Gen::frequency(
    [
      (5, @Testing.Gen::int_between(0, 3)),
      (2, @Testing.Gen::int_between(0, 120)),
      (1, @Testing.Gen::int_between(2147483000, 2147483647)),
    ][:],
  )
  let pre_id = @Testing.Gen::one_of(
    [
      "0", "1", "2", "9", "10", "11", "100", "alpha", "beta", "rc", "a", "A", "Z",
      "b", "-", "x-1", "0a", "a0", "1a", "alpha1", "al",
    ][:],
  )
  let build_id = @Testing.Gen::one_of(
    ["001", "0", "build", "sha-5114f85", "20130313144700", "B", "-"][:],
  )
  let pre = @Testing.Gen::frequency(
    [
      (2, @Testing.Gen::constant(([] : Array[String]))),
      (3, pre_id.array_of(max_len=3)),
    ][:],
  )
  let build = @Testing.Gen::frequency(
    [
      (2, @Testing.Gen::constant(([] : Array[String]))),
      (1, build_id.array_of(max_len=2)),
    ][:],
  )
  @Testing.Gen::zip3(component, component, component)
  .zip(pre.zip(build))
  .map(parts => {
    let ((major, minor, patch), (prerelease, build_meta)) = parts
    @Data.SemVer::make(
      major,
      minor,
      patch,
      prerelease=prerelease[:],
      build_meta=build_meta[:],
    )
  })
}

///|
test "SemVer::from_string is strict and explains failures" {
  let v = @Data.SemVer::from_string("1.2.3-alpha.1+build.42")
  assert_eq(v, semver_v("1.2.3-alpha.1+build.42"))
  assert_eq(v.format(), "1.2.3-alpha.1+build.42")
  assert_eq(@Data.SemVer::from_string("0.0.0"), @Data.SemVer::make(0, 0, 0))
  assert_eq(@Data.SemVer::from_string("2147483647.0.0").major(), 2147483647)
  assert_eq(
    @Data.SemVer::from_string("1.0.0--.-a-+-.0-0").format(),
    "1.0.0--.-a-+-.0-0",
  )
  // Hyphens after the first one belong to the pre-release, '+' inside build is invalid.
  assert_eq(@Data.SemVer::from_string("1.0.0-a-b").prerelease(), ["a-b"])
  assert_eq(@Data.SemVer::from_string("1.0.0+a-b").build_meta(), ["a-b"])
  assert_eq(@Data.SemVer::from_string("1.0.0+001").build_meta(), ["001"])
  for
    bad in [
      "", "1", "1.2", "1.2.3.4", "v1.2.3", " 1.2.3", "1.2.3 ", "01.2.3", "1.02.3",
      "1.2.03", "-1.2.3", "1.2.x", "1..3", "1.2.3-", "1.2.3-01", "1.2.3-a..b", "1.2.3-a.",
      "1.2.3+", "1.2.3+a+b", "1.2.3+bad$meta", "1.2.3-b@d", "2147483648.0.0", "a.b.c",
      "1.2.3-é",
    ] {
    assert_true(semver_strict_error(bad) is Some(_), msg="should fail: " + bad)
  }
  assert_eq(
    semver_strict_error("1.2"),
    Some("Invalid SemVer \"1.2\": expected MAJOR.MINOR.PATCH"),
  )
  assert_true(
    semver_strict_error("01.2.3")
    .unwrap()
    .contains("major must be a non-negative integer without leading zeros"),
  )
  assert_true(
    semver_strict_error("1.2.3-01")
    .unwrap()
    .contains("numeric pre-release identifier"),
  )
  assert_true(
    semver_strict_error("1.2.3+").unwrap().contains("build identifier"),
  )
  assert_true(
    semver_strict_error("1.2.99999999999")
    .unwrap()
    .contains("patch must fit a 32-bit signed integer"),
  )
  // The lenient parser accepts what the strict one rejects.
  assert_eq(@Data.SemVer::parse(" v1.2.3 "), Some(@Data.SemVer::make(1, 2, 3)))
}

///|
test "SemVer predicates, comparisons, min/max, between and clamp" {
  let a = semver_v("1.2.3")
  let pre = semver_v("1.2.3-rc.1")
  let built = semver_v("1.2.3+build.7")
  let b = semver_v("2.0.0")
  assert_true(built.has_build())
  assert_false(a.has_build())
  assert_false(pre.has_build())
  assert_true(semver_v("0.9.0").is_initial_development())
  assert_false(a.is_initial_development())
  // equals is structural (build metadata included); precedence ignores build metadata.
  assert_true(a.equals(semver_v("1.2.3")))
  assert_false(a.equals(built))
  assert_eq(a.compare(built), 0)
  assert_true(pre.is_less_than(a))
  assert_false(a.is_less_than(built))
  assert_true(a.is_less_than_or_equal_to(built))
  assert_true(b.is_greater_than(a))
  assert_false(built.is_greater_than(a))
  assert_true(built.is_greater_than_or_equal_to(a))
  assert_false(pre.is_greater_than_or_equal_to(a))
  assert_true(a.between(minimum=pre, maximum=b))
  assert_true(a.between(minimum=a, maximum=a))
  assert_true(built.between(minimum=a, maximum=a))
  assert_false(pre.between(minimum=a, maximum=b))
  assert_false(a.between(minimum=b, maximum=pre))
  assert_true(a.min(b).equals(a))
  assert_true(b.min(a).equals(a))
  assert_true(a.max(b).equals(b))
  // Ties prefer the receiver.
  assert_true(a.min(built).equals(a))
  assert_true(built.min(a).equals(built))
  assert_true(a.max(built).equals(a))
  assert_true(built.max(a).equals(built))
  assert_true(semver_v("3.0.0").clamp(minimum=a, maximum=b).equals(b))
  assert_true(pre.clamp(minimum=a, maximum=b).equals(a))
  assert_true(built.clamp(minimum=a, maximum=b).equals(built))
  assert_eq(Hash::hash(a), Hash::hash(semver_v("1.2.3")))
  assert_true(Hash::hash(a) != Hash::hash(pre))
}

///|
test "SemVer precedence chain from semver.org section 11" {
  let chain = [
    "0.9.9", "1.0.0-0", "1.0.0-1", "1.0.0-2", "1.0.0-10", "1.0.0-A", "1.0.0-alpha",
    "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11",
    "1.0.0-rc.1", "1.0.0", "1.0.1-0", "1.0.1", "1.1.0", "2.0.0", "2.1.0", "2.1.1",
    "10.0.0",
  ].map(semver_v)
  for i, a in chain {
    for j, b in chain {
      assert_eq(semver_sign(a.compare(b)), semver_sign(i.compare(j)))
      assert_eq(a.is_less_than(b), i < j)
      assert_eq(a.is_greater_than_or_equal_to(b), i >= j)
    }
  }
}

///|
test "SemVer with_prerelease, with_build and release" {
  let v = semver_v("1.2.3-alpha+b1")
  assert_eq(v.with_prerelease(["rc", "1"][:]).format(), "1.2.3-rc.1+b1")
  assert_eq(v.with_prerelease([][:]).format(), "1.2.3+b1")
  assert_eq(v.with_build(["sha", "001"][:]).format(), "1.2.3-alpha+sha.001")
  assert_eq(v.with_build([][:]).format(), "1.2.3-alpha")
  assert_eq(v.release(), @Data.SemVer::make(1, 2, 3))
  assert_eq(v.release().release(), @Data.SemVer::make(1, 2, 3))
  // The original is untouched.
  assert_eq(v.format(), "1.2.3-alpha+b1")
  let bad_pre : Array[Array[String]] = [
    [""],
    ["a.b"],
    ["01"],
    ["ok", "b@d"],
    ["a+b"],
  ]
  for ids in bad_pre {
    let failed = try {
      ignore(v.with_prerelease(ids[:]))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
  }
  let bad_build : Array[Array[String]] = [[""], ["a.b"], ["x", "é"], ["a+b"]]
  for ids in bad_build {
    let failed = try {
      ignore(v.with_build(ids[:]))
      false
    } catch {
      _ => true
    }
    assert_true(failed)
  }
  // Numeric build identifiers may have leading zeros, "0" is a valid pre-release identifier.
  assert_eq(v.with_build(["007"][:]).build_meta(), ["007"])
  assert_eq(v.with_prerelease(["0"][:]).prerelease(), ["0"])
}

///|
test "SemVer pre-release bumps" {
  let v = semver_v("1.2.3+build")
  assert_eq(v.bump_premajor().format(), "2.0.0-0")
  assert_eq(v.bump_premajor(identifier="beta").format(), "2.0.0-beta.0")
  assert_eq(v.bump_preminor().format(), "1.3.0-0")
  assert_eq(v.bump_preminor(identifier="rc").format(), "1.3.0-rc.0")
  assert_eq(v.bump_prepatch().format(), "1.2.4-0")
  assert_eq(v.bump_prepatch(identifier="alpha").format(), "1.2.4-alpha.0")
  // A numeric identifier is kept as given.
  assert_eq(v.bump_prepatch(identifier="7").format(), "1.2.4-7.0")
  // bump_prerelease on a release behaves like bump_prepatch.
  assert_eq(v.bump_prerelease().format(), "1.2.4-0")
  assert_eq(v.bump_prerelease(identifier="beta").format(), "1.2.4-beta.0")
  // On a pre-release: increment the right-most numeric identifier...
  assert_eq(semver_v("1.2.3-0").bump_prerelease().format(), "1.2.3-1")
  assert_eq(
    semver_v("1.2.3-alpha.9").bump_prerelease().format(),
    "1.2.3-alpha.10",
  )
  assert_eq(
    semver_v("1.2.3-alpha.1.x").bump_prerelease().format(),
    "1.2.3-alpha.2.x",
  )
  assert_eq(semver_v("1.2.3-1.2").bump_prerelease().format(), "1.2.3-1.3")
  assert_eq(
    semver_v("1.2.3-rc.99999999999999999999").bump_prerelease().format(),
    "1.2.3-rc.100000000000000000000",
  )
  // ...or append 0 when there is none.
  assert_eq(semver_v("1.2.3-alpha").bump_prerelease().format(), "1.2.3-alpha.0")
  // A matching identifier keeps counting, a different one restarts.
  assert_eq(
    semver_v("1.2.3-alpha.4+b").bump_prerelease(identifier="alpha").format(),
    "1.2.3-alpha.5",
  )
  assert_eq(
    semver_v("1.2.3-alpha.4").bump_prerelease(identifier="beta").format(),
    "1.2.3-beta.0",
  )
  // Invalid identifiers and component overflow raise.
  let invalid = try {
    ignore(v.bump_premajor(identifier="no.dots"))
    false
  } catch {
    @Data.SemVerError::InvalidSemVer(_) => true
  }
  assert_true(invalid)
  let invalid_pre = try {
    ignore(semver_v("1.0.0-a").bump_prerelease(identifier="01"))
    false
  } catch {
    _ => true
  }
  assert_true(invalid_pre)
  let top = @Data.SemVer::make(2147483647, 2147483647, 2147483647)
  let kinds : Array[@Data.SemVerReleaseType] = [
    Major,
    Premajor,
    Minor,
    Preminor,
    Patch,
    Prepatch,
    Prerelease,
  ]
  for kind in kinds {
    let overflowed = try {
      ignore(top.bump(kind))
      false
    } catch {
      _ => true
    }
    assert_true(overflowed, msg="overflow: " + kind.to_string())
  }
}

///|
test "SemVer::bump by release type and SemVerReleaseType names" {
  let v = semver_v("1.2.3")
  assert_eq(v.bump(Major), v.bump_major())
  assert_eq(v.bump(Minor), v.bump_minor())
  assert_eq(v.bump(Patch), v.bump_patch())
  assert_eq(v.bump(Premajor).format(), "2.0.0-0")
  assert_eq(v.bump(Preminor, identifier="rc").format(), "1.3.0-rc.0")
  assert_eq(v.bump(Prepatch, identifier="rc").format(), "1.2.4-rc.0")
  assert_eq(v.bump(Prerelease).format(), "1.2.4-0")
  // The identifier is ignored by the non-pre release types.
  assert_eq(v.bump(Major, identifier="rc").format(), "2.0.0")
  let names = [
    "major", "premajor", "minor", "preminor", "patch", "prepatch", "prerelease",
  ]
  let kinds : Array[@Data.SemVerReleaseType] = [
    Major,
    Premajor,
    Minor,
    Preminor,
    Patch,
    Prepatch,
    Prerelease,
  ]
  for i, kind in kinds {
    assert_eq(kind.to_string(), names[i])
    assert_eq(@Data.SemVerReleaseType::from_string(names[i]), Some(kind))
  }
  assert_eq(@Data.SemVerReleaseType::from_string("Major"), None)
  assert_eq(@Data.SemVerReleaseType::from_string(""), None)
}

///|
test "SemVer::difference follows node-semver diff" {
  let diff = (a : String, b : String) => semver_v(a).difference(semver_v(b))
  assert_eq(diff("1.2.3", "1.2.3"), None)
  assert_eq(diff("1.2.3", "1.2.3+build"), None)
  assert_eq(diff("1.2.3", "2.0.0"), Some(Major))
  assert_eq(diff("2.0.0", "1.2.3"), Some(Major))
  assert_eq(diff("1.2.3", "1.3.0"), Some(Minor))
  assert_eq(diff("1.2.3", "1.2.4"), Some(Patch))
  assert_eq(diff("1.2.3", "2.0.0-rc.1"), Some(Premajor))
  assert_eq(diff("1.2.3", "1.3.0-rc.1"), Some(Preminor))
  assert_eq(diff("1.2.3", "1.2.4-rc.1"), Some(Prepatch))
  assert_eq(diff("1.2.3-rc.1", "1.2.3-rc.2"), Some(Prerelease))
  assert_eq(diff("1.2.3-alpha", "1.2.3-beta"), Some(Prerelease))
  // Leaving a pre-release names the release it was a pre-release of.
  assert_eq(diff("2.0.0-rc.1", "2.0.0"), Some(Major))
  assert_eq(diff("1.3.0-rc.1", "1.3.0"), Some(Minor))
  assert_eq(diff("1.2.3-rc.1", "1.2.3"), Some(Patch))
  assert_eq(diff("1.2.3", "1.2.3-rc.1"), Some(Patch))
  assert_eq(diff("1.0.0-rc.1", "1.0.1"), Some(Major))
  assert_eq(diff("1.1.0-rc.1", "1.1.1"), Some(Patch))
  assert_eq(diff("1.1.0-rc.1", "2.0.0"), Some(Major))
  assert_eq(diff("1.1.1-rc.1", "1.2.0"), Some(Minor))
}

///|
test "SemVerRange comparator constructors, between and min/max satisfying" {
  let v = semver_v("1.2.3")
  let gt = @Data.SemVerRange::greater_than(v)
  let ge = @Data.SemVerRange::greater_than_or_equal_to(v)
  let lt = @Data.SemVerRange::less_than(v)
  let le = @Data.SemVerRange::less_than_or_equal_to(v)
  assert_eq(gt.format(), ">1.2.3")
  assert_eq(ge.format(), ">=1.2.3")
  assert_eq(lt.format(), "<1.2.3")
  assert_eq(le.format(), "<=1.2.3")
  assert_eq(@Data.SemVerRange::parse(">1.2.3"), Some(gt))
  assert_eq(@Data.SemVerRange::parse("<=1.2.3"), Some(le))
  assert_false(gt.matches(v))
  assert_true(gt.matches(semver_v("1.2.4")))
  assert_true(ge.matches(v))
  assert_false(ge.matches(semver_v("1.2.2")))
  assert_true(lt.matches(semver_v("1.2.2")))
  assert_false(lt.matches(v))
  assert_true(le.matches(v))
  assert_false(le.matches(semver_v("1.2.4")))
  let range = @Data.SemVerRange::between(minimum=v, maximum=semver_v("2.0.0"))
  assert_eq(range.format(), ">=1.2.3 <=2.0.0")
  assert_eq(@Data.SemVerRange::parse(">=1.2.3 <=2.0.0"), Some(range))
  assert_true(range.matches(v))
  assert_true(range.matches(semver_v("2.0.0")))
  assert_true(range.matches(semver_v("1.9.9")))
  assert_false(range.matches(semver_v("1.2.2")))
  assert_false(range.matches(semver_v("2.0.1")))
  let versions = [
    "0.9.0", "1.2.3+first", "1.5.0", "1.2.3+second", "2.0.0+a", "2.0.0+b", "3.1.0",
  ].map(semver_v)
  assert_eq(
    range.max_satisfying(versions[:]).map(x => x.format()),
    Some("2.0.0+a"),
  )
  assert_eq(
    range.min_satisfying(versions[:]).map(x => x.format()),
    Some("1.2.3+first"),
  )
  let caret = @Data.SemVerRange::caret(v)
  assert_eq(
    caret.max_satisfying(versions[:]).map(x => x.format()),
    Some("1.5.0"),
  )
  assert_eq(
    @Data.SemVerRange::any().max_satisfying(versions[:]).map(x => x.format()),
    Some("3.1.0"),
  )
  assert_eq(
    @Data.SemVerRange::any().min_satisfying(versions[:]).map(x => x.format()),
    Some("0.9.0"),
  )
  assert_eq(
    @Data.SemVerRange::greater_than(semver_v("9.0.0")).max_satisfying(
      versions[:],
    ),
    None,
  )
  assert_eq(range.min_satisfying([][:]), None)
  assert_eq(
    Hash::hash(range),
    Hash::hash(@Data.SemVerRange::parse(">=1.2.3 <=2.0.0").unwrap()),
  )
}

///|
test "property: SemVer parse/format round trip" {
  semver_must_pass(
    @Testing.check_result(
      semver_gen(),
      v => {
        let text = v.format()
        if @Data.SemVer::parse(text) != Some(v) {
          return Err("parse(format(v)) != v for " + text)
        }
        let strict = @Data.SemVer::from_string(text) catch {
          err => return Err("from_string failed: " + err.to_string())
        }
        if strict != v || strict.format() != text {
          return Err("from_string(format(v)) != v for " + text)
        }
        // Accessors rebuild the same version.
        let rebuilt = @Data.SemVer::make(
          v.major(),
          v.minor(),
          v.patch(),
          prerelease=v.prerelease()[:],
          build_meta=v.build_meta()[:],
        )
        if rebuilt != v ||
          (v.is_prerelease() != text.contains("-") && !v.has_build()) ||
          v.has_build() != text.contains("+") {
          return Err("accessors disagree for " + text)
        }
        // with_* accept every identifier the generator produced, and are inverses of release.
        let again = v
          .release()
          .with_prerelease(v.prerelease()[:])
          .with_build(v.build_meta()[:]) catch {
            err => return Err("with_* failed: " + err.to_string())
          }
        if again != v || Hash::hash(again) != Hash::hash(v) {
          return Err("release/with_* round trip for " + text)
        }
        Ok(())
      },
      runs=500,
      seed=31UL,
    ),
  )
}

///|
test "property: SemVer ordering laws and semver.org precedence" {
  let gen = semver_gen()
  semver_must_pass(
    @Testing.check_result(
      @Testing.Gen::zip3(gen, gen, gen),
      triple => {
        let (a, b, c) = triple
        let ab = semver_sign(a.compare(b))
        if a.compare(a) != 0 {
          return Err("reflexivity")
        }
        if ab != -semver_sign(b.compare(a)) {
          return Err("antisymmetry")
        }
        if a.compare(b) <= 0 && b.compare(c) <= 0 && a.compare(c) > 0 {
          return Err("transitivity")
        }
        if ab != semver_sign(semver_model_compare(a, b)) {
          return Err(
            "precedence differs from the semver.org model: " +
            a.format() +
            " vs " +
            b.format(),
          )
        }
        // Build metadata never affects precedence; equality implies equal precedence.
        let a_x = a.with_build(["x"][:]) catch {
          err => return Err("with_build failed: " + err.to_string())
        }
        let a_plain = a.with_build([][:]) catch {
          err => return Err("with_build failed: " + err.to_string())
        }
        let b_plain = b.with_build([][:]) catch {
          err => return Err("with_build failed: " + err.to_string())
        }
        if a.compare(a_x) != 0 || a_plain.compare(b_plain) != a.compare(b) {
          return Err("build metadata affected precedence")
        }
        if a == b && ab != 0 {
          return Err("== without equal precedence")
        }
        // A pre-release sorts below its release and above the previous release line.
        if a.is_prerelease() && !(a < a.release()) {
          return Err("pre-release is not below its release")
        }
        // Named comparisons agree with compare.
        if a.is_less_than(b) != (ab < 0) ||
          a.is_less_than_or_equal_to(b) != (ab <= 0) ||
          a.is_greater_than(b) != (ab > 0) ||
          a.is_greater_than_or_equal_to(b) != (ab >= 0) {
          return Err("named comparisons")
        }
        let lo = a.min(b)
        let hi = a.max(b)
        if lo.compare(hi) > 0 ||
          !c.clamp(minimum=lo, maximum=hi).between(minimum=lo, maximum=hi) ||
          (
            c.between(minimum=lo, maximum=hi) !=
            (c.clamp(minimum=lo, maximum=hi) == c) &&
            c.between(minimum=lo, maximum=hi)
          ) {
          return Err("min/max/clamp/between")
        }
        if c.between(minimum=lo, maximum=hi) &&
          c.clamp(minimum=lo, maximum=hi) != c {
          return Err("clamp changed a value inside the range")
        }
        // With include_prerelease, ranges built from comparators agree with the
        // comparisons.
        let between = @Data.SemVerRange::between(minimum=lo, maximum=hi)
        let gt = @Data.SemVerRange::greater_than(a)
        let le = @Data.SemVerRange::less_than_or_equal_to(a)
        let lt = @Data.SemVerRange::less_than(a)
        let ge = @Data.SemVerRange::greater_than_or_equal_to(a)
        if between.matches(c, include_prerelease=true) !=
          c.between(minimum=lo, maximum=hi) ||
          gt.matches(b, include_prerelease=true) != (ab < 0) ||
          le.matches(b, include_prerelease=true) != (ab >= 0) ||
          lt.matches(b, include_prerelease=true) != (ab > 0) ||
          ge.matches(b, include_prerelease=true) != (ab <= 0) {
          return Err("range comparators")
        }
        // By default (node-semver), a pre-release only matches when a comparator
        // carries a pre-release on the same major.minor.patch.
        let admits = (bound : @Data.SemVer, v : @Data.SemVer) => {
          !v.is_prerelease() || (bound.is_prerelease() && bound.same_core(v))
        }
        if between.matches(c) !=
          (
            c.between(minimum=lo, maximum=hi) &&
            (!c.is_prerelease() || admits(lo, c) || admits(hi, c))
          ) ||
          gt.matches(b) != (ab < 0 && admits(a, b)) ||
          le.matches(b) != (ab >= 0 && admits(a, b)) ||
          lt.matches(b) != (ab > 0 && admits(a, b)) ||
          ge.matches(b) != (ab <= 0 && admits(a, b)) {
          return Err("range comparators (pre-release rule)")
        }
        // difference is symmetric and None exactly for equal precedence.
        if a.difference(b) != b.difference(a) ||
          (a.difference(b) is None) != (ab == 0) {
          return Err("difference")
        }
        Ok(())
      },
      runs=800,
      seed=32UL,
    ),
  )
}

///|
test "property: SemVer bumps raise precedence and difference names them" {
  // Small components only: bumps of Int32::MAX raise (covered by a unit test).
  let small = @Testing.Gen::int_between(0, 40)
  let pre = @Testing.Gen::one_of(["0", "7", "alpha", "rc", "x-1"][:]).array_of(
    max_len=3,
  )
  let gen = @Testing.Gen::zip3(small, small, small)
    .zip(pre)
    .map(parts => {
      let ((major, minor, patch), prerelease) = parts
      @Data.SemVer::make(major, minor, patch, prerelease=prerelease[:])
    })
  semver_must_pass(
    @Testing.check_result(
      gen.zip(
        @Testing.Gen::option_of(@Testing.Gen::one_of(["beta", "rc", "5"][:])),
      ),
      case => {
        let (v, identifier) = case
        let kinds : Array[@Data.SemVerReleaseType] = [
          Major,
          Premajor,
          Minor,
          Preminor,
          Patch,
          Prepatch,
          Prerelease,
        ]
        for kind in kinds {
          let next = v.bump(kind, identifier?) catch {
            err => return Err("bump raised: " + err.to_string())
          }
          let label = v.format() +
            " --" +
            kind.to_string() +
            "--> " +
            next.format()
          let is_pre_kind = kind
            is (Premajor | Preminor | Prepatch | Prerelease)
          if next.has_build() || next.is_prerelease() != is_pre_kind {
            return Err("shape: " + label)
          }
          // Every bump except a restarted pre-release line strictly increases precedence.
          let restarted = kind is Prerelease &&
            v.is_prerelease() &&
            identifier is Some(id) &&
            v.prerelease()[0] != id
          if !restarted && !(next > v) {
            return Err("not increasing: " + label)
          }
          if is_pre_kind && identifier is Some(id) && next.prerelease()[0] != id {
            return Err("identifier not applied: " + label)
          }
          // From a release, difference recovers the release type that was applied
          // (a pre-release bump of a release is a prepatch).
          if !v.is_prerelease() {
            let expected : @Data.SemVerReleaseType = if kind is Prerelease {
              Prepatch
            } else {
              kind
            }
            if v.difference(next) != Some(expected) {
              return Err("difference: " + label)
            }
          }
        }
        if v.is_prerelease() {
          let next = v.bump_prerelease() catch {
            err => return Err("bump_prerelease raised: " + err.to_string())
          }
          if v.difference(next) != Some(Prerelease) ||
            v.difference(v.release()) is (None | Some(Prerelease)) {
            return Err("pre-release difference for " + v.format())
          }
        }
        Ok(())
      },
      runs=400,
      seed=33UL,
    ),
  )
}

///|
test "property: SemVerRange max/min satisfying pick extreme matches" {
  let gen = semver_gen()
  semver_must_pass(
    @Testing.check_result(
      @Testing.Gen::zip3(gen, gen, gen.array_of(max_len=8)),
      case => {
        let (a, b, versions) = case
        let range = @Data.SemVerRange::between(
          minimum=a.min(b),
          maximum=a.max(b),
        )
        let matching = versions.filter(v => range.matches(v))
        match
          (range.max_satisfying(versions[:]), range.min_satisfying(versions[:])) {
          (None, None) =>
            if matching.is_empty() {
              Ok(())
            } else {
              Err("missed")
            }
          (Some(hi), Some(lo)) => {
            if !range.matches(hi) || !range.matches(lo) {
              return Err("selected a non-matching version")
            }
            for v in matching {
              if v.compare(hi) > 0 || v.compare(lo) < 0 {
                return Err("not extreme")
              }
            }
            // First wins on ties.
            let first_hi = matching.iter().find_first(v => v.compare(hi) == 0)
            let first_lo = matching.iter().find_first(v => v.compare(lo) == 0)
            if first_hi != Some(hi) || first_lo != Some(lo) {
              return Err("tie not resolved to the first candidate")
            }
            Ok(())
          }
          _ => Err("max and min disagree about emptiness")
        }
      },
      runs=400,
      seed=34UL,
    ),
  )
}
