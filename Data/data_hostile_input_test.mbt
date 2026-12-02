///|
/// Deterministic xorshift64* PRNG for the hostile-input fuzz harness.
priv struct DataHostileRng {
  mut state : UInt64
}

///|
fn DataHostileRng::new(seed : UInt64) -> DataHostileRng {
  { state: if seed == 0UL { 0x9E3779B97F4A7C15UL } else { seed }, }
}

///|
fn DataHostileRng::next(self : DataHostileRng) -> UInt64 {
  let mut x = self.state
  x = x ^ (x >> 12)
  x = x ^ (x << 25)
  x = x ^ (x >> 27)
  self.state = x
  x * 0x2545F4914F6CDD1DUL
}

///|
fn DataHostileRng::below(self : DataHostileRng, n : Int32) -> Int32 {
  if n <= 0 {
    0
  } else {
    (self.next() >> 33).to_int() % n
  }
}

///|
let dh_alphabet : Array[Char] = [
  '[', ']', '{', '}', '"', '\'', ':', ',', '\n', '\r', '\t', '\\', '#', '-', '?',
  '&', '*', '!', '|', '>', '<', '%', '@', '/', '=', '.', '0', '9', 'x', '~', ' ',
  '\u{0}', '\u{1F680}', '\u{FFFF}', 'e', '+', ';', '$', '(', ')', 'a', 'u', 'n',
  't', 'f',
]

///|
/// Apply one random structural mutation to `chars` (in place).
fn dh_mutate_chars(rng : DataHostileRng, chars : Array[Char]) -> Unit {
  let n = chars.length()
  match rng.below(7) {
    0 =>
      if n > 0 {
        chars[rng.below(n)] = dh_alphabet[rng.below(dh_alphabet.length())]
      }
    1 =>
      chars.insert(
        rng.below(n + 1),
        dh_alphabet[rng.below(dh_alphabet.length())],
      )
    2 =>
      if n > 0 {
        let start = rng.below(n)
        let len = rng.below(n - start) + 1
        for _ in 0..<len {
          chars.remove(start) |> ignore
        }
      }
    3 =>
      if n > 0 {
        // duplicate a slice somewhere else (grows nesting / repeats tokens)
        let start = rng.below(n)
        let len = {
          let l = rng.below(n - start) + 1
          if l > 64 {
            64
          } else {
            l
          }
        }
        let slice = chars[start:start + len].to_owned()
        let at = rng.below(chars.length() + 1)
        for i, c in slice {
          chars.insert(at + i, c)
        }
      }
    4 =>
      if n > 0 {
        let cut = rng.below(n)
        while chars.length() > cut {
          chars.pop() |> ignore
        }
      }
    5 =>
      if n > 1 {
        let i = rng.below(n)
        let j = rng.below(n)
        let t = chars[i]
        chars[i] = chars[j]
        chars[j] = t
      }
    _ => {
      // random short garbage
      let at = rng.below(n + 1)
      for i in 0..<rng.below(6) {
        chars.insert(at + i, Int32::unsafe_to_char(rng.below(0x80)))
      }
    }
  }
}

///|
/// Produce `count` mutated variants of `samples` (1-4 mutations each), plus
/// some fully random strings.
fn dh_text_cases(
  samples : Array[String],
  seed : UInt64,
  count : Int32,
) -> Array[String] {
  let rng = DataHostileRng::new(seed)
  let out : Array[String] = []
  for s in samples {
    out.push(s)
  }
  for i in 0..<count {
    if i % 10 == 9 {
      let sb = StringBuilder()
      for _ in 0..<rng.below(48) {
        sb.write_char(dh_alphabet[rng.below(dh_alphabet.length())])
      }
      out.push(sb.to_string())
      continue
    }
    let chars : Array[Char] = samples[rng.below(samples.length())]
      .iter()
      .collect()
    for _ in 0..<(rng.below(4) + 1) {
      dh_mutate_chars(rng, chars)
    }
    out.push(String::from_array(chars))
  }
  out
}

///|
fn dh_repeat(s : String, n : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<n {
    sb.write_string(s)
  }
  sb.to_string()
}

///|
fn[A] dh_opt(f : () -> A raise) -> A? {
  Some(f()) catch {
    _ => None
  }
}

///|
fn dh_rx(pattern : String, flags~ : String = "") -> @Data.RegExp {
  @Data.RegExp::new(pattern, flags~) catch {
    e => abort("bad test pattern \{pattern}: \{e}")
  }
}

///|
test "RegExp: catastrophic patterns and long inputs run in linear time without overflowing" {
  let long_a = dh_repeat("a", 200_000)
  // Exponential under backtracking: (a+)+b on 26 'a's took ~36 s.
  assert_false(dh_rx("^(a+)+b").test_(dh_repeat("a", 5_000)))
  assert_false(dh_rx("(a|aa)*c").test_(dh_repeat("a", 5_000)))
  assert_false(dh_rx("(a*)*b").test_(dh_repeat("a", 5_000)))
  // One recursion per character under backtracking: SIGSEGV on 200k chars.
  assert_eq(dh_rx("a*").find(long_a).map(m => m.end()), Some(200_000))
  assert_eq(dh_rx("(?:a|b)+$").find(long_a).map(m => m.start()), Some(0))
  assert_eq(dh_rx("a*?$").find(long_a).map(m => m.start()), Some(0))
  assert_eq(dh_rx("[ab]+").find_all(long_a + "c" + long_a).length(), 2)
}

///|
test "RegExp: hostile patterns fail to compile instead of crashing" {
  for
    pattern in [
      dh_repeat("(", 100_000) + "a" + dh_repeat(")", 100_000),
      dh_repeat("(?:", 300) + "a" + dh_repeat(")", 300),
      "(a{1000}){1000}",
      "a{99999999999999999999}",
    ] {
    let failed = try {
      ignore(@Data.RegExp::new(pattern))
      false
    } catch {
      @Data.RegExpError::InvalidPattern(_) => true
      _ => false
    }
    assert_true(failed, msg=pattern.length().to_string())
  }
  // Bounded nesting and counted repetitions still work below the limits.
  assert_true(dh_rx(dh_repeat("(", 200) + "a" + dh_repeat(")", 200)).test_("a"))
  assert_true(dh_rx("^a{3,5}$").test_("aaaa"))
  assert_false(dh_rx("^a{3,5}$").test_("aaaaaa"))
}

///|
test "RegExp: Pike VM keeps JavaScript leftmost-first semantics" {
  let m = dh_rx("(a|ab)(c|bcd)(d*)").find("abcd").unwrap()
  assert_eq(
    (m.matched(), m.groups()),
    ("abcd", [Some("a"), Some("bcd"), Some("")]),
  )
  assert_eq(dh_rx("a+?").find("aaa").map(m => m.matched()), Some("a"))
  assert_eq(
    dh_rx("a+").find("baaa").map(m => (m.start(), m.end())),
    Some((1, 4)),
  )
  assert_eq(dh_rx("x*").find_all("axx").map(m => m.matched()), ["", "xx", ""])
  assert_eq(dh_rx("(a)|b").find("b").map(m => m.groups()), Some([None]))
  assert_eq(dh_rx("^b").find("ab"), None)
  assert_eq(dh_rx("^b", flags="m").find("a\nb").map(m => m.start()), Some(2))
  assert_eq(dh_rx("\\bfoo\\b", flags="i").test_("a FOO b"), true)
}

///|
test "Hostile input: mutated RegExp/SemVer/Glob/PathFilter/JsonPointer/ByteSize inputs never crash" {
  let regexps = [
    "^(a|b)*?c{2,3}[^x-z\\d]\\b$", "(?:\\w+\\s)*\\x41\\u0042.", "[\\]a-]|\\(|\\{1}",
  ]
  let subject = "abccc ab_c AB 9 x (" + dh_repeat("ab", 20)
  for p in dh_text_cases(regexps, 11UL, 1500) {
    match dh_opt(() => @Data.RegExp::new(p)) {
      Some(r) => {
        ignore(r.find_all(subject))
        ignore(r.test_(p))
      }
      None => ()
    }
    ignore(dh_opt(() => @Data.RegExp::new("a", flags=p)))
  }
  let semvers = ["1.2.3-alpha.1+build.5", "0.0.0", "10.20.30-rc.1"]
  let ranges = [
    "^1.2.3 || ~2.0 - 3.x", ">=1.0.0 <2.0.0-0", "1.x || >=2.5.0 || 5.0.0 - 7.2.3",
  ]
  let v = @Data.SemVer::make(1, 2, 3)
  for s in dh_text_cases(semvers, 12UL, 1000) {
    ignore(dh_opt(() => @Data.SemVer::from_string(s)))
    ignore(@Data.SemVer::parse(s))
  }
  for s in dh_text_cases(ranges, 13UL, 1000) {
    match @Data.SemVerRange::parse(s) {
      Some(r) => ignore(r.matches(v))
      None => ()
    }
  }
  let globs = ["src/**/*.{mbt,mbti}", "!a/[!b-d]?/**", "**/x/**/y/*.?s"]
  let paths = ["src/a/b/c.mbt", "a/e/f/g", "x/y/z.ts", ".hidden/x/y/a.js"]
  for g in dh_text_cases(globs, 14UL, 1000) {
    let glob = @Data.Glob::make(g)
    for p in paths {
      ignore(glob.matches(p))
    }
    ignore(glob.matches(g))
  }
  let ignores = [
    "# c\nnode_modules/\n!keep/**\n/build\n*.log\n\\#x\n**/tmp/**\n",
  ]
  for s in dh_text_cases(ignores, 15UL, 800) {
    match dh_opt(() => @Data.PathFilter::gitignore(s)) {
      Some(f) =>
        for p in paths {
          ignore(dh_opt(() => f.excludes(p)))
        }
      None => ()
    }
    match dh_opt(() => @Data.PathFilter::dockerignore(s)) {
      Some(f) =>
        for p in paths {
          ignore(dh_opt(() => f.excludes(p, directory=true)))
        }
      None => ()
    }
  }
  let misc = [
    "/a~1b/~0c/0", "#/a%20b/c", "1.5 GiB", "12.5e3", "-3/4", "2024-01-02T03:04:05.678+01:00",
  ]
  for s in dh_text_cases(misc, 16UL, 1000) {
    ignore(dh_opt(() => @Data.JsonPointer::parse(s)))
    ignore(@Data.JsonPointer::parse_uri_fragment(s))
    ignore(@Data.ByteSize::parse(s))
    ignore(@Data.BigDecimal::from_string(s))
    ignore(@Data.Rational::from_string(s))
    ignore(dh_opt(() => @Data.DateTime::make(s)))
  }
}

///|
test "Hostile input: adversarial glob patterns match in polynomial time" {
  let a40 = dh_repeat("a", 40)
  assert_false(@Data.Glob::make(dh_repeat("*a", 20) + "b").matches(a40))
  let deep = dh_repeat("a/", 60) + "c"
  assert_false(@Data.Glob::make(dh_repeat("**/a/", 15) + "b").matches(deep))
  let f = @Data.PathFilter::gitignore(dh_repeat("**/a/", 15) + "b\n")
  assert_false(f.excludes(deep))
}
