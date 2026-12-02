///|
fn glob_test_match(
  pattern : String,
  path : String,
  dot~ : Bool = false,
) -> Bool {
  @Data.Glob::make(pattern, dot~).matches(path)
}

///|
test "Glob Effect documentation examples" {
  let sources = @Data.Glob::make("src/**/*.{ts,tsx}")
  assert_true(sources.matches("src/index.ts"))
  assert_true(sources.matches("src/ui/Button.tsx"))
  assert_false(sources.matches("src/.cache/index.ts"))
  assert_false(sources.matches("test/index.ts"))
  assert_false(sources.matches("src/index.js"))
  let tests = @Data.Glob::make("**/*.test.ts")
  assert_eq(tests.filter(["src/a.ts", "src/a.test.ts", "test/b.test.ts"]), [
    "src/a.test.ts", "test/b.test.ts",
  ])
  assert_true(tests.matches("./src/a.test.ts"))
  // `**` matches zero segments
  assert_true(tests.matches("a.test.ts"))
  let name = "report[1].txt"
  assert_false(glob_test_match(name, name))
  assert_true(glob_test_match(@Data.Glob::escape(name), name))
  // extended glob syntax is not interpreted, ordinary wildcards still apply
  assert_true(glob_test_match("?(a)", "x(a)"))
  assert_false(glob_test_match("!a", "b"))
  assert_true(glob_test_match("!a", "!a"))
}

///|
test "Glob star, question mark and separators" {
  assert_true(glob_test_match("*", "a"))
  assert_true(glob_test_match("*", "abc.txt"))
  // `*` and `?` never cross a separator
  assert_false(glob_test_match("*", "a/b"))
  assert_false(glob_test_match("a?b", "a/b"))
  assert_true(glob_test_match("*/*", "a/b"))
  assert_false(glob_test_match("*/*", "a/b/c"))
  assert_true(glob_test_match("a*", "a"))
  assert_true(glob_test_match("a*c", "abbbc"))
  assert_true(glob_test_match("a*c", "ac"))
  assert_false(glob_test_match("a*c", "abcd"))
  // several stars need backtracking
  assert_true(glob_test_match("*a*b*c", "xxaxxbxxabc"))
  assert_true(glob_test_match("a*b?c*", "aXXbYcZZ"))
  assert_false(glob_test_match("a*b?c", "ab_d"))
  assert_true(glob_test_match("***.md", "x.md"))
  assert_true(glob_test_match("?", "x"))
  assert_false(glob_test_match("?", ""))
  assert_false(glob_test_match("?", "xy"))
  assert_true(glob_test_match("??", "xy"))
  // one code point, not one UTF-16 unit
  assert_true(glob_test_match("?", "😀"))
  assert_true(glob_test_match("a?c", "a😀c"))
  assert_true(glob_test_match("caf[é]", "café"))
  // literal patterns
  assert_true(glob_test_match("a/b/c.txt", "a/b/c.txt"))
  assert_false(glob_test_match("a/b/c.txt", "a/b/c.tx"))
  assert_false(glob_test_match("a/b", "a/b/c"))
  assert_false(glob_test_match("a/b/c", "a/b"))
  // the empty pattern and the empty path match nothing
  assert_false(glob_test_match("", ""))
  assert_false(glob_test_match("", "a"))
  assert_false(glob_test_match("*", ""))
  assert_false(glob_test_match("**", ""))
}

///|
test "Glob globstar across separators" {
  assert_true(glob_test_match("**", "a"))
  assert_true(glob_test_match("**", "a/b/c"))
  assert_true(glob_test_match("a/**/b", "a/b"))
  assert_true(glob_test_match("a/**/b", "a/x/b"))
  assert_true(glob_test_match("a/**/b", "a/x/y/z/b"))
  assert_false(glob_test_match("a/**/b", "a/x/y/z/c"))
  assert_false(glob_test_match("a/**/b", "x/a/b"))
  assert_true(glob_test_match("a/**", "a/b/c"))
  // a trailing `**` also matches zero segments
  assert_true(glob_test_match("a/**", "a"))
  assert_true(glob_test_match("**/b", "b"))
  assert_true(glob_test_match("**/b", "a/a/b"))
  assert_false(glob_test_match("**/b", "a/a/bb"))
  // consecutive globstars collapse
  assert_true(glob_test_match("a/**/**/b", "a/b"))
  assert_true(glob_test_match("**/**", "x/y"))
  assert_true(glob_test_match("**/a/**/b/**", "1/a/2/3/b/4"))
  assert_true(glob_test_match("**/a/**/b/**", "a/b"))
  assert_false(glob_test_match("**/a/**/b/**", "b/a"))
  // `**` is only special as a whole segment
  assert_false(glob_test_match("a**", "a/b"))
  assert_true(glob_test_match("a**", "abc"))
  assert_false(glob_test_match("**.ts", "a/b.ts"))
  assert_true(glob_test_match("**.ts", "b.ts"))
  // a `.` or `..` segment after `**` makes the pattern match nothing
  assert_false(glob_test_match("**/.", "a"))
  assert_false(glob_test_match("**/../a", "a"))
  assert_false(glob_test_match("**/./a", "a"))
}

///|
test "Glob dotfiles" {
  assert_false(glob_test_match("*", ".hidden"))
  assert_true(glob_test_match("*", ".hidden", dot=true))
  assert_false(glob_test_match("?hidden", ".hidden"))
  assert_false(glob_test_match("[.]hidden", ".hidden"))
  // a pattern segment that itself starts with `.` may match dotfiles
  assert_true(glob_test_match(".*", ".hidden"))
  assert_true(glob_test_match(".hid*", ".hidden"))
  assert_true(glob_test_match(".hidden", ".hidden"))
  assert_true(glob_test_match("\\.h*", ".hidden"))
  // an inner dot is not special
  assert_true(glob_test_match("*", "a.b"))
  assert_true(glob_test_match("a*", "a.b"))
  // `**` skips dot directories and dot files unless `dot` is set
  assert_false(glob_test_match("**", ".git/config"))
  assert_false(glob_test_match("**", "a/.git/config"))
  assert_false(glob_test_match("**/config", ".git/config"))
  assert_false(glob_test_match("a/**", "a/.env"))
  assert_true(glob_test_match("**", ".git/config", dot=true))
  assert_true(glob_test_match("**/config", "a/.git/config", dot=true))
  assert_true(glob_test_match("a/**", "a/.env", dot=true))
  assert_true(glob_test_match("**/.git/*", "a/.git/config"))
  assert_false(glob_test_match("a/*/c", "a/.b/c"))
  assert_true(glob_test_match("a/.*/c", "a/.b/c"))
  // wildcards never match `.` or `..`, even with `dot`
  assert_false(glob_test_match("*", ".", dot=true))
  assert_false(glob_test_match(".*", "."))
  assert_false(glob_test_match(".*", "..", dot=true))
  assert_false(glob_test_match("a/.*", "a/..", dot=true))
  assert_false(glob_test_match("**", "..", dot=true))
  assert_true(glob_test_match(".", "."))
  assert_true(glob_test_match("a/../b", "a/../b"))
}

///|
test "Glob bracket classes" {
  assert_true(glob_test_match("[abc]", "b"))
  assert_false(glob_test_match("[abc]", "d"))
  assert_true(glob_test_match("[a-c]x", "bx"))
  assert_false(glob_test_match("[a-c]x", "dx"))
  // negation with `!` and `^`
  assert_true(glob_test_match("[!a-c]x", "dx"))
  assert_false(glob_test_match("[!a-c]x", "ax"))
  assert_true(glob_test_match("[^a-c]x", "dx"))
  assert_false(glob_test_match("[^a-c]x", "cx"))
  // a negated class still cannot match a separator or a leading dot
  assert_false(glob_test_match("a[!x]b", "a/b"))
  assert_false(glob_test_match("[!a]b", ".b"))
  // `]` first is a member; `-` last is a member
  assert_true(glob_test_match("[]]", "]"))
  assert_true(glob_test_match("[]a]", "a"))
  assert_true(glob_test_match("[!]]", "x"))
  assert_false(glob_test_match("[!]]", "]"))
  assert_true(glob_test_match("[a-]", "-"))
  assert_true(glob_test_match("[a-]", "a"))
  assert_false(glob_test_match("[a-]", "b"))
  // escapes inside a class
  assert_true(glob_test_match("[\\]]", "]"))
  assert_true(glob_test_match("[\\!a]", "!"))
  assert_true(glob_test_match("[a\\-c]", "-"))
  assert_false(glob_test_match("[a\\-c]", "b"))
  // POSIX classes
  assert_true(glob_test_match("[[:digit:]]*", "1abc"))
  assert_false(glob_test_match("[[:digit:]]*", "abc"))
  assert_true(glob_test_match("[[:alpha:][:digit:]_]", "_"))
  assert_true(glob_test_match("[[:upper:]][[:lower:]]", "Ab"))
  assert_false(glob_test_match("[[:upper:]][[:lower:]]", "aB"))
  assert_true(glob_test_match("[![:space:]]", "x"))
  assert_false(glob_test_match("[![:space:]]", " "))
  assert_true(glob_test_match("[[:xdigit:]][[:word:]][[:punct:]]", "f_!"))
  // an unknown POSIX name falls back to ordinary members
  assert_true(glob_test_match("[[:nope:]]", ":]"))
  // an unclosed `[` is literal, and `[` inside a closed class is a member
  assert_true(glob_test_match("[a", "[a"))
  assert_true(glob_test_match("a[", "a["))
  assert_true(glob_test_match("[a[b", "[a[b"))
  assert_true(glob_test_match("[a[b]", "["))
  assert_true(glob_test_match("[a[b]", "a"))
  assert_true(glob_test_match("[a[b]", "b"))
  assert_false(glob_test_match("[a[b]", "[a[b]"))
  assert_true(glob_test_match("[]", "[]"))
  // a class cannot span a separator: both halves are literal
  assert_true(glob_test_match("[a/b]", "[a/b]"))
  assert_false(glob_test_match("[a/b]", "a"))
  // braces and commas inside a class are members
  assert_true(glob_test_match("[{,}]x", "{x"))
  assert_true(glob_test_match("[{,}]x", ",x"))
  assert_true(glob_test_match("[{,}]x", "}x"))
  assert_false(glob_test_match("[{,}]x", "x"))
}

///|
test "Glob brace expansion" {
  assert_true(glob_test_match("{a,b}", "a"))
  assert_true(glob_test_match("{a,b}", "b"))
  assert_false(glob_test_match("{a,b}", "c"))
  assert_true(glob_test_match("x{a,b}y", "xay"))
  assert_false(glob_test_match("x{a,b}y", "xy"))
  // empty alternatives
  assert_true(glob_test_match("a{,b}", "a"))
  assert_true(glob_test_match("a{,b}", "ab"))
  // nested braces
  let nested = @Data.Glob::make("{a,b{c,d{e,f}}}.js")
  assert_eq(
    nested.filter([
      "a.js", "bc.js", "bde.js", "bdf.js", "b.js", "bd.js", "c.js", "abc.js",
    ]),
    ["a.js", "bc.js", "bde.js", "bdf.js"],
  )
  // several groups multiply; alternatives may contain separators and wildcards
  let multi = @Data.Glob::make("{src,test}/**/*.{mbt,md}")
  assert_true(multi.matches("src/a/b.mbt"))
  assert_true(multi.matches("test/README.md"))
  assert_false(multi.matches("docs/README.md"))
  assert_true(glob_test_match("{a/b,c}/d", "a/b/d"))
  assert_true(glob_test_match("{a/b,c}/d", "c/d"))
  assert_false(glob_test_match("{a/b,c}/d", "a/d"))
  assert_true(glob_test_match("{*.ts,lib/**}", "x.ts"))
  assert_true(glob_test_match("{*.ts,lib/**}", "lib/a/b"))
  // braces without a comma, and unbalanced braces, are literal
  assert_true(glob_test_match("{a}", "{a}"))
  assert_false(glob_test_match("{a}", "a"))
  assert_true(glob_test_match("{a,b", "{a,b"))
  assert_true(glob_test_match("a,b}", "a,b}"))
  assert_true(glob_test_match("{{a,b}}", "{a}"))
  // escaped braces and commas are literal
  assert_true(glob_test_match("\\{a,b\\}", "{a,b}"))
  assert_false(glob_test_match("\\{a,b\\}", "a"))
  assert_true(glob_test_match("{a\\,b,c}", "a,b"))
  assert_true(glob_test_match("{a\\,b,c}", "c"))
  assert_false(glob_test_match("{a\\,b,c}", "a"))
  // more than 10,000 alternatives: the braces stay literal
  let huge = "{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}"
  assert_false(glob_test_match(huge, "aaaaaaaaaaaaaa"))
  assert_true(glob_test_match(huge, huge))
  assert_true(
    glob_test_match("{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}", "abababab"),
  )
}

///|
test "Glob escapes, directories, absolute and normalised paths" {
  assert_true(glob_test_match("a\\*b", "a*b"))
  assert_false(glob_test_match("a\\*b", "axb"))
  assert_true(glob_test_match("a\\?", "a?"))
  assert_false(glob_test_match("a\\?", "ab"))
  assert_true(glob_test_match("\\[a\\]", "[a]"))
  assert_true(glob_test_match("a\\\\b", "a\\b"))
  // a trailing backslash is literal
  assert_true(glob_test_match("a\\", "a\\"))
  // escape() quotes all syntax characters
  assert_eq(
    @Data.Glob::escape("a*b?c[d]e{f,g}h\\i"),
    "a\\*b\\?c\\[d\\]e\\{f,g\\}h\\\\i",
  )
  assert_eq(@Data.Glob::escape("plain/path.txt"), "plain/path.txt")
  for literal in ["a*b?c", "[x]{y,z}", "back\\slash", "**", "{a,b}"] {
    let glob = @Data.Glob::make(@Data.Glob::escape(literal))
    assert_true(glob.matches(literal))
    assert_false(glob.matches("other"))
  }
  // a trailing `/` (or `/.`) only matches directories: paths ending in `/`
  assert_true(glob_test_match("a/", "a/"))
  assert_false(glob_test_match("a/", "a"))
  assert_true(glob_test_match("a/.", "a/"))
  assert_false(glob_test_match("a/.", "a"))
  assert_true(glob_test_match("*/", "dir/"))
  assert_false(glob_test_match("*/", "file"))
  assert_true(glob_test_match("**/", "a/b/"))
  assert_false(glob_test_match("**/", "a/b"))
  // a pattern without the trailing slash accepts files and directories
  assert_true(glob_test_match("a", "a/"))
  assert_true(glob_test_match("*.d", "conf.d/"))
  // empty and `.` segments are ignored in paths and patterns
  assert_true(glob_test_match("x/y", "x//y"))
  assert_true(glob_test_match("x/y", "./x/./y"))
  assert_true(glob_test_match("x/./y", "x/y"))
  assert_true(glob_test_match("./x//y", "x/y"))
  // absolute paths: only a rooted pattern matches a rooted path
  assert_true(glob_test_match("/usr/*", "/usr/bin"))
  assert_false(glob_test_match("/usr/*", "usr/bin"))
  assert_false(glob_test_match("usr/*", "/usr/bin"))
  assert_false(glob_test_match("*/usr/bin", "/usr/bin"))
  assert_false(glob_test_match("**/bin", "/usr/bin"))
  assert_true(glob_test_match("/**/bin", "/usr/bin"))
  assert_true(glob_test_match("C:/Users/*", "C:/Users/me"))
  assert_false(glob_test_match("C:/Users/*", "D:/Users/me"))
  assert_false(glob_test_match("*/Users/me", "C:/Users/me"))
  // UNC patterns and paths never match
  assert_false(glob_test_match("//server/share", "//server/share"))
  assert_false(glob_test_match("**", "//server/share"))
  assert_true(glob_test_match("/a", "///a"))
}

///|
test "Glob value semantics" {
  let glob = @Data.Glob::make("src/*.mbt")
  assert_eq(glob.pattern(), "src/*.mbt")
  assert_false(glob.dot())
  assert_true(@Data.Glob::make("*", dot=true).dot())
  assert_true(glob == @Data.Glob::make("src/*.mbt"))
  assert_false(glob == @Data.Glob::make("src/*.mbt", dot=true))
  assert_false(glob == @Data.Glob::make("src/*.md"))
  assert_eq(glob.to_json(), {
    "_id": "Glob",
    "pattern": "src/*.mbt",
    "dot": false,
  })
  assert_eq(
    glob.to_string(),
    "Glob({\"_id\":\"Glob\",\"pattern\":\"src/*.mbt\",\"dot\":false})",
  )
  let set : Map[@Data.Glob, Int32] = Map([])
  set[glob] = 1
  set[@Data.Glob::make("src/*.mbt")] = 2
  assert_eq(set.length(), 1)
  // new is an alias of make
  assert_true(@Data.Glob::new("a?").matches("ab"))
}

///|
test "Glob property: escaped literals match themselves, star is a superset" {
  let alphabet = @Testing.Gen::one_of(
    ["a", "b", ".", "*", "?", "[", "]", "{", "}", ",", "\\", "!", "-", "é"][:],
  )
  let report = @Testing.check_result(
    alphabet.array_of(max_len=8),
    parts => {
      let name = parts.join("")
      if name == "" || name == "." || name == ".." {
        return Ok(())
      }
      let escaped = @Data.Glob::make(@Data.Glob::escape(name))
      if !escaped.matches(name) {
        return Err("escaped pattern does not match \{name}")
      }
      if escaped.matches(name + "x") || escaped.matches("x" + name) {
        return Err("escaped pattern matches more than \{name}")
      }
      if !@Data.Glob::make("*", dot=true).matches(name) {
        return Err("* (dot) does not match \{name}")
      }
      if @Data.Glob::make("*").matches(name) == name.has_prefix(".") {
        return Err("* dot rule is wrong for \{name}")
      }
      if !@Data.Glob::make("dir/**/" + @Data.Glob::escape(name)).matches(
          "dir/x/y/" + name,
        ) {
        return Err("globstar prefix does not match \{name}")
      }
      Ok(())
    },
    runs=300,
    seed=1337UL,
  )
  assert_true(report.is_passed())
}
