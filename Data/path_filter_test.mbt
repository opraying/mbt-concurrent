///|
test "PathFilter Effect documentation examples" {
  // make: including a file inside an excluded directory
  let filter = @Data.PathFilter::make([
    @Data.PathFilterRule::exclude("dist", subtree=Inherit),
    @Data.PathFilterRule::include_("dist/index.d.ts"),
  ])
  assert_true(filter.excludes("dist/index.js"))
  assert_false(filter.excludes("dist/index.d.ts"))
  // fromInput
  let sources = @Data.PathFilter::from_patterns(["src/**/*.ts", "!**/*.test.ts"])
  let ignored = @Data.PathFilter::from_input([
    Rule(@Data.PathFilterRule::exclude("dist")),
  ])
  assert_true(sources.excludes("README.md"))
  assert_false(ignored.excludes("README.md"))
  // select
  let selection = @Data.PathFilter::select_patterns([
    "src/**/*.ts", "!**/*.test.ts",
  ])
  assert_false(selection.excludes("src/index.ts"))
  assert_true(selection.excludes("src/index.test.ts"))
  assert_true(selection.excludes("README.md"))
  assert_true(selection.excludes("src/.cache/x.ts"))
  // exclude: barrier vs inherit
  let keep = @Data.PathFilterRule::include_("logs/keep.log")
  let barrier = @Data.PathFilter::make([
    @Data.PathFilterRule::exclude("logs"),
    keep,
  ])
  let inheriting = @Data.PathFilter::make([
    @Data.PathFilterRule::exclude("logs", subtree=Inherit),
    keep,
  ])
  assert_true(barrier.excludes("logs/keep.log"))
  assert_false(inheriting.excludes("logs/keep.log"))
  assert_true(inheriting.excludes("logs/debug.log"))
  // concat: layering a nested filter
  let root = @Data.PathFilter::make([@Data.PathFilterRule::exclude("**/*.log")])
  let nested = @Data.PathFilter::make([
    @Data.PathFilterRule::include_("keep.log", scope="logs"),
  ])
  let layered = root.concat(nested)
  assert_false(layered.excludes("logs/keep.log"))
  assert_true(layered.excludes("keep.log"))
  // restrict: selecting files that are not ignored
  let ignore_file = @Data.PathFilter::gitignore("*.log\n!keep.log\n")
  let restricted = @Data.PathFilter::from_pattern("**/*.ts").restrict(
    ignore_file,
  )
  assert_false(restricted.excludes("src/index.ts"))
  assert_true(restricted.excludes("keep.log"))
  // match: the deciding rule
  let logs = @Data.PathFilterRule::exclude("**/*.log")
  let keep2 = @Data.PathFilterRule::include_("logs/keep.log")
  let decided = @Data.PathFilter::make([logs, keep2])
  assert_true(
    decided.match_rule("logs/debug.log") is Excluded(r) &&
    physical_equal(r, logs),
  )
  assert_true(
    decided.match_rule("logs/keep.log") is Included(r) &&
    physical_equal(r, keep2),
  )
  assert_true(decided.match_rule("src/index.ts") is NoMatch)
  // excludes: directories
  let build = @Data.PathFilter::make([
    @Data.PathFilterRule::exclude("build", directory_only=true),
  ])
  assert_false(build.excludes("build"))
  assert_true(build.excludes("build", directory=true))
  assert_true(build.excludes("build/out.js"))
  // empty keeps everything
  assert_false(@Data.PathFilter::empty().excludes("any/path"))
  assert_true(@Data.PathFilter::empty().rules().is_empty())
}

///|
test "IgnoreFile Effect documentation examples" {
  let git = @Data.PathFilter::gitignore("node_modules/\n*.log\n!keep.log\n")
  assert_true(git.excludes("node_modules", directory=true))
  assert_true(git.excludes("src/debug.log"))
  assert_false(git.excludes("keep.log"))
  // a file named node_modules is not matched by the directory rule
  assert_false(git.excludes("node_modules"))
  let nested = @Data.PathFilter::gitignore("*.log\n").concat(
    @Data.PathFilter::gitignore("!/keep.log\n", scope="logs"),
  )
  assert_true(nested.excludes("keep.log"))
  assert_false(nested.excludes("logs/keep.log"))
  assert_true(nested.excludes("logs/other.log"))
  let docker = @Data.PathFilter::dockerignore(
    "node_modules\n!node_modules/keep.txt\n",
  )
  assert_true(docker.excludes("node_modules/pkg/index.js"))
  assert_false(docker.excludes("node_modules/keep.txt"))
  let lone : Result[@Data.PathFilter, @Data.IgnoreFileParseError] = Ok(
    @Data.PathFilter::dockerignore("!"),
  ) catch {
    e => Err(e)
  }
  assert_true(lone is Err(_))
}

///|
test "gitignore spec: negation cannot re-include below an excluded directory" {
  // git: "It is not possible to re-include a file if a parent directory of that
  // file is excluded."
  let dir_excluded = @Data.PathFilter::gitignore("logs/\n!logs/keep.log\n")
  assert_true(dir_excluded.excludes("logs/keep.log"))
  // excluding the contents instead of the directory allows the exception
  let contents = @Data.PathFilter::gitignore("logs/*\n!logs/keep.log\n")
  assert_false(contents.excludes("logs/keep.log"))
  assert_true(contents.excludes("logs/debug.log"))
  // last matching line wins
  let order = @Data.PathFilter::gitignore("*.txt\n!b.txt\n*.txt\n")
  assert_true(order.excludes("b.txt"))
  // a backslash escapes a leading '!' or '#'
  let escaped = @Data.PathFilter::gitignore("\\!important\n\\#file\n#comment\n")
  assert_true(escaped.excludes("!important"))
  assert_true(escaped.excludes("#file"))
  assert_false(escaped.excludes("#comment"))
}

///|
test "gitignore spec: anchoring, directory-only and ** forms" {
  let f = @Data.PathFilter::gitignore(
    "/root.txt\ndoc/frotz/\nfrotz2/\nfoo/bar\n",
  )
  assert_true(f.excludes("root.txt"))
  // a leading slash anchors to the scope
  assert_false(f.excludes("sub/root.txt"))
  // a middle slash anchors too
  assert_true(f.excludes("doc/frotz", directory=true))
  assert_false(f.excludes("a/doc/frotz", directory=true))
  assert_true(f.excludes("foo/bar"))
  assert_false(f.excludes("a/foo/bar"))
  // only a trailing slash: a directory at any depth
  assert_true(f.excludes("a/b/frotz2", directory=true))
  assert_false(f.excludes("a/b/frotz2"))
  let stars = @Data.PathFilter::gitignore("**/lib\nabc/**\na/**/z\n")
  assert_true(stars.excludes("lib"))
  assert_true(stars.excludes("x/y/lib"))
  // abc/** matches everything inside abc, not abc itself
  assert_false(stars.excludes("abc", directory=true))
  assert_true(stars.excludes("abc/x"))
  assert_true(stars.excludes("abc/d/e"))
  // a/**/z matches zero or more directories in between
  assert_true(stars.excludes("a/z"))
  assert_true(stars.excludes("a/x/z"))
  assert_true(stars.excludes("a/x/y/z"))
  assert_false(stars.excludes("b/a/z"))
  // any other ** is a plain *
  let plain = @Data.PathFilter::gitignore("a**b\n")
  assert_true(plain.excludes("aXb"))
  assert_false(plain.excludes("a/x/b"))
}

///|
test "gitignore spec: trailing spaces, escapes, classes and malformed lines" {
  let f = @Data.PathFilter::gitignore(
    "trail   \nkeep\\ \nstar\\*\n[a-c].txt\n[!x]y\n[[:digit:]]z\n",
  )
  // unescaped trailing spaces are dropped, an escaped one is kept
  assert_true(f.excludes("trail"))
  assert_false(f.excludes("trail "))
  assert_true(f.excludes("keep "))
  assert_false(f.excludes("keep"))
  // escaped wildcards are literal
  assert_true(f.excludes("star*"))
  assert_false(f.excludes("starX"))
  assert_true(f.excludes("b.txt"))
  assert_false(f.excludes("d.txt"))
  assert_true(f.excludes("ay"))
  assert_false(f.excludes("xy"))
  assert_true(f.excludes("7z"))
  // malformed lines (unclosed class, trailing backslash, unknown class) match
  // nothing and do not disturb the rest of the file
  let bad = @Data.PathFilter::gitignore("[a\nback\\\n[[:nope:]]\nok\n")
  assert_eq(bad.rules().length(), 1)
  assert_true(bad.excludes("ok"))
  assert_false(bad.excludes("[a"))
  // BOM, CRLF line endings and blank lines
  let crlf = @Data.PathFilter::gitignore("\u{FEFF}a\r\n\r\n  \r\nb\r\n")
  assert_true(crlf.excludes("a"))
  assert_true(crlf.excludes("b"))
  // a whitespace-only line trims to nothing and produces no rule
  assert_eq(crlf.rules().length(), 2)
  // '.' and empty segments make a line match nothing
  assert_eq(@Data.PathFilter::gitignore("a/./b\na//b\n").rules().length(), 0)
}

///|
test "gitignore scope: rules apply strictly below the scope and the scope is validated" {
  let f = @Data.PathFilter::gitignore("*.log\n/top.txt\n", scope="pkg/sub")
  assert_true(f.excludes("pkg/sub/a.log"))
  assert_true(f.excludes("pkg/sub/deep/a.log"))
  assert_false(f.excludes("pkg/a.log"))
  assert_false(f.excludes("a.log"))
  assert_true(f.excludes("pkg/sub/top.txt"))
  assert_false(f.excludes("pkg/sub/x/top.txt"))
  // the scope directory itself is never matched by its own rules
  assert_false(
    @Data.PathFilter::gitignore("sub\n", scope="sub").excludes(
      "sub",
      directory=true,
    ),
  )
  for scope in ["a//b", "./a", "a/..", "/a", "a/"] {
    let raised = try {
      ignore(@Data.PathFilter::gitignore("", scope~))
      false
    } catch {
      InvalidScope(s) => s == scope
      _ => false
    }
    assert_true(raised, msg="scope \{scope}")
  }
}

///|
test "dockerignore: cleaning, inheriting semantics and parse error positions" {
  let f = @Data.PathFilter::dockerignore(
    "# comment\n  ./build/  \n/tmp\n!build/keep\n**/*.bak\n",
  )
  assert_true(f.excludes("build", directory=true))
  assert_true(f.excludes("build/out"))
  assert_false(f.excludes("build/keep"))
  assert_true(f.excludes("tmp/x"))
  assert_true(f.excludes("x.bak"))
  assert_true(f.excludes("a/b/x.bak"))
  // Docker ignores whether a path is a directory
  assert_eq(f.excludes("tmp", directory=true), f.excludes("tmp"))
  // d, !d/keep, d: the third line does not change the result for d
  let repeat = @Data.PathFilter::dockerignore("d\n!d/keep\nd\n")
  assert_false(repeat.excludes("d/keep"))
  assert_true(repeat.excludes("d/other"))
  // errors report the 1-based line (counting comments and blanks) and the
  // trimmed pattern
  let err = try {
    ignore(@Data.PathFilter::dockerignore("ok\n\n# c\n  [*]  \n"))
    None
  } catch {
    IgnoreFileParseError(line~, pattern~, message~) =>
      Some((line, pattern, message))
  }
  assert_eq(
    err,
    Some(
      (
        4, "[*]", "\"*\" inside a bracket class is regular expression syntax in Docker; escape it as \"\\*\" to match it literally",
      ),
    ),
  )
  let shown = try {
    ignore(@Data.PathFilter::dockerignore("a\n!\n"))
    ""
  } catch {
    e => e.to_string()
  }
  assert_eq(
    shown, "IgnoreFileParseError: line 2: illegal exclusion pattern: \"!\" (!)",
  )
}

///|
test "PathFilter errors: invalid patterns, scopes, paths, rules and concat" {
  let pattern = try {
    ignore(@Data.PathFilterRule::exclude("../x"))
    ""
  } catch {
    e => e.message()
  }
  assert_eq(
    pattern, "PathFilter patterns must be relative, without \"..\" segments or escaped \"/\": ../x",
  )
  let path = try {
    ignore(@Data.PathFilter::empty().excludes("a/../b"))
    ""
  } catch {
    e => e.to_string()
  }
  assert_eq(
    path, "PathFilterError: PathFilter paths must not contain \"..\" segments: a/../b",
  )
  let barrier = try {
    ignore(@Data.PathFilterRule::include_("x", subtree=Barrier))
    false
  } catch {
    InvalidRule(_) => true
    _ => false
  }
  assert_true(barrier)
  let matcher_scope = try {
    ignore(
      @Data.PathFilterRule::exclude_matcher(
        @Data.PathMatcher::make((_, _) => true),
        scope="a/./b",
      ),
    )
    false
  } catch {
    InvalidScope(_) => true
    _ => false
  }
  assert_true(matcher_scope)
  let mixed = try {
    ignore(
      @Data.PathFilter::select_patterns(["a"]).concat(@Data.PathFilter::empty()),
    )
    false
  } catch {
    IncompatibleFilters(_) => true
    _ => false
  }
  assert_true(mixed)
}

///|
test "PathFilter paths: empty and dot segments are dropped, ancestors are directories" {
  let f = @Data.PathFilter::make([
    @Data.PathFilterRule::exclude("src", directory_only=true, subtree=Inherit),
    @Data.PathFilterRule::include_("src/keep.ts"),
  ])
  assert_true(f.excludes("./src//a.ts"))
  assert_false(f.excludes("src/./keep.ts"))
  // a trailing slash does not mark a directory
  assert_false(f.excludes("src/"))
  assert_true(f.excludes("src/", directory=true))
  // the root itself is decided by no rule
  assert_true(f.match_rule("") is NoMatch)
  assert_true(f.match_rule("./") is NoMatch)
  // '.' only names the root, so this rule never matches
  let dot = @Data.PathFilter::make([@Data.PathFilterRule::exclude(".")])
  assert_false(dot.excludes("."))
  assert_false(dot.excludes("a"))
}

///|
test "PathFilter restrictions: last excluding restriction decides match_rule" {
  let selection = @Data.PathFilter::select_patterns(["**"])
  let no_dist = @Data.PathFilter::gitignore("dist/\n")
  let no_tests = @Data.PathFilter::gitignore("*.test.ts\n")
  let f = selection.restrict(no_dist.restrict(no_tests))
  assert_eq(f.restrictions().length(), 2)
  assert_false(f.excludes("src/a.ts"))
  assert_true(f.excludes("dist/a.ts"))
  assert_true(f.excludes("src/a.test.ts"))
  // a restriction's own inclusion cannot add a path the selection drops
  let only_ts = @Data.PathFilter::select_patterns(["**/*.ts"]).restrict(
    @Data.PathFilter::gitignore("*\n!*.md\n"),
  )
  assert_true(only_ts.excludes("README.md"))
  match f.match_rule("dist/a.test.ts") {
    Excluded(rule) => assert_eq(rule.to_json(), no_tests.rules()[0].to_json())
    other => fail("expected the last restriction to decide, got \{other}")
  }
  // restrict keeps the left default
  assert_true(f.default_excludes())
  assert_false(no_dist.restrict(selection).default_excludes())
}

///|
test "PathFilter Show and ToJson mirror Effect toJSON" {
  let f = @Data.PathFilter::select([
    Pattern("src/**"),
    Rule(
      @Data.PathFilterRule::exclude(
        "*.log",
        directory_only=true,
        scope="a/b",
        subtree=Inherit,
      ),
    ),
  ]).restrict(@Data.PathFilter::empty())
  assert_eq(
    f.to_string(),
    "PathFilter({\"_id\":\"PathFilter\",\"rules\":[{\"_tag\":\"Include\",\"directoryOnly\":false,\"scope\":[],\"subtree\":\"self\"},{\"_tag\":\"Exclude\",\"directoryOnly\":true,\"scope\":[\"a\",\"b\"],\"subtree\":\"inherit\"}],\"default\":\"exclude\",\"restrictions\":[{\"_id\":\"PathFilter\",\"rules\":[],\"default\":\"include\",\"restrictions\":[]}]})",
  )
  let rule = f.rules()[1]
  assert_true(rule.is_exclude())
  assert_false(rule.is_include())
  assert_true(rule.directory_only())
  assert_eq(rule.scope(), ["a", "b"])
  assert_eq(rule.subtree(), Inherit)
  assert_eq(rule.subtree().to_string(), "inherit")
  assert_eq(@Data.PathFilterSubtree::SelfOnly.to_string(), "self")
  assert_true(rule.matcher().matches("x.log", directory=true))
  assert_eq(@Data.PathFilterMatch::NoMatch.to_string(), "NoMatch")
}

///|
test "PathMatcher: custom matchers, from_glob and matches_below" {
  let seen : Array[String] = []
  let custom = @Data.PathMatcher::make(
    (path, directory) => {
      seen.push(path)
      directory && path.has_suffix("cache")
    },
    matches_below=dir => dir == "" || dir == "tmp",
  )
  assert_true(custom.matches("tmp/cache", directory=true))
  assert_false(custom.matches("tmp/cache"))
  assert_false(custom.matches_below("src"))
  assert_true(custom.matches_below("tmp"))
  let f = @Data.PathFilter::make([
    @Data.PathFilterRule::exclude_matcher(custom, scope="w"),
  ])
  assert_true(f.excludes("w/tmp/cache", directory=true))
  assert_true(f.excludes("w/tmp/cache/x"))
  assert_false(f.excludes("tmp/cache", directory=true))
  // matchers see scope-relative paths
  assert_true(seen.contains("tmp/cache"))
  let no_hint = @Data.PathMatcher::make((_, _) => false)
  assert_true(no_hint.matches_below("anything"))
  let glob = @Data.PathMatcher::from_glob(@Data.Glob::make("src/*.ts"))
  assert_true(glob.matches("src/a.ts"))
  assert_false(glob.matches("src/.a.ts"))
  assert_false(glob.matches(""))
  assert_true(glob.matches_below(""))
  assert_true(glob.matches_below("src"))
  assert_false(glob.matches_below("lib"))
  assert_false(glob.matches_below("src/a.ts"))
}

///|
test "PathFilterCursor: walk decisions, pruning, candidates and links" {
  let f = @Data.PathFilter::select_patterns(["src/lib/*.ts"])
  let root = f.cursor()
  assert_true(root.kept())
  assert_true(root.can_descend())
  assert_eq(root.candidates(), Some(["src"]))
  let src = root.step("src", directory=true)
  assert_false(src.kept())
  assert_true(src.can_descend())
  assert_eq(src.candidates(), Some(["lib"]))
  let other = root.step("docs", directory=true)
  assert_false(other.can_descend())
  let lib = src.step("lib", directory=true)
  assert_eq(lib.candidates(), None)
  assert_true(lib.step("a.ts", directory=false).kept())
  assert_false(lib.step("a.js", directory=false).kept())
  // a file never descends
  assert_false(lib.step("a.ts", directory=false).can_descend())
  // links: an inclusion reached through ** does not follow a link
  let deep = @Data.PathFilter::select_patterns(["**/*.ts"])
  let link = deep.cursor().step("linked", directory=true, link=true)
  assert_false(link.can_descend())
  let dir = deep.cursor().step("linked", directory=true)
  assert_true(dir.can_descend())
  // explicit segments do follow it
  let explicit = @Data.PathFilter::select_patterns(["linked/*.ts"])
  assert_true(
    explicit.cursor().step("linked", directory=true, link=true).can_descend(),
  )
  // directory-sensitive rules
  assert_true(
    @Data.PathFilter::make([
      @Data.PathFilterRule::exclude("x", directory_only=true),
    ])
    .cursor()
    .needs_directory(),
  )
  assert_false(@Data.PathFilter::dockerignore("x\n").cursor().needs_directory())
  // a barrier exclusion prunes everything below
  let barrier = @Data.PathFilter::gitignore("dist/\n!dist/keep\n").cursor()
  let dist = barrier.step("dist", directory=true)
  assert_false(dist.kept())
  assert_false(dist.can_descend())
  assert_false(dist.step("keep", directory=false).kept())
}

///|
fn pf_prop_rules() -> Array[@Data.PathFilterRule] raise {
  let patterns = [
    "a", "b", "a/b", "*", "**/b", "a/**", "*.x", ".h", "b/*", "**",
  ]
  let out : Array[@Data.PathFilterRule] = []
  for i, p in patterns {
    out.push(@Data.PathFilterRule::exclude(p, subtree=Barrier))
    out.push(
      @Data.PathFilterRule::exclude(
        p,
        subtree=Inherit,
        directory_only=i % 2 == 0,
      ),
    )
    out.push(@Data.PathFilterRule::exclude(p, subtree=SelfOnly, scope="a"))
    out.push(@Data.PathFilterRule::include_(p, subtree=SelfOnly))
    out.push(@Data.PathFilterRule::include_(p, subtree=Inherit, dot=false))
    out.push(
      @Data.PathFilterRule::include_(p, scope="b", directory_only=i % 3 == 0),
    )
  }
  out
}

///|
// (rule indices, filter kind, path segments, is directory)
fn pf_prop_gen() -> @Testing.Gen[(Array[Int32], Int32, Array[String], Bool)] {
  let names = ["a", "b", "c.x", ".h", "x"]
  let rules = @Testing.Gen::int_between(0, 59).array_of(max_len=6)
  let kind = @Testing.Gen::int_between(0, 3)
  let path = @Testing.Gen::one_of(names[:]).non_empty_array_of(max_len=4)
  rules
  .zip3(kind, path)
  .zip(@Testing.Gen::bool())
  .map(p => {
    let ((r, k, s), d) = p
    (r, k, s, d)
  })
}

///|
fn pf_prop_filter(
  pool : Array[@Data.PathFilterRule],
  indices : Array[Int32],
  kind : Int32,
) -> @Data.PathFilter raise {
  let rules = indices.map(i => pool[i])
  let base = @Data.PathFilter::make(rules)
  match kind {
    0 => base
    1 => @Data.PathFilter::select(rules.map(r => Rule(r)))
    2 => @Data.PathFilter::select_patterns(["**/*.x", "a/**"]).restrict(base)
    _ => base.restrict(@Data.PathFilter::gitignore("b/\n!b/x\n"))
  }
}

///|
test "PathFilter property: the walk cursor agrees with excludes and prunes soundly" {
  let pool = pf_prop_rules()
  let report = @Testing.check(
    pf_prop_gen(),
    input => {
      let (indices, kind, segments, directory) = input
      let path = segments.join("/")
      let outcome = try {
        let filter = pf_prop_filter(pool, indices, kind)
        let excluded = filter.excludes(path, directory~)
        let mut cursor = filter.cursor()
        let mut pruned = false
        for i, segment in segments {
          if !cursor.can_descend() {
            pruned = true
          }
          if cursor.candidates() is Some(names) && !names.contains(segment) {
            pruned = true
          }
          let is_dir = i < segments.length() - 1 || directory
          cursor = cursor.step(segment, directory=is_dir)
        }
        // a pruned path must be excluded; the cursor agrees with excludes
        cursor.kept() == !excluded && (!pruned || excluded)
      } catch {
        _ => false
      }
      outcome
    },
    runs=2000,
    seed=42UL,
  )
  assert_true(report.is_passed(), msg=@debug.to_string(report))
}

///|
test "PathFilter property: excludes is consistent with match_rule and restrict intersects" {
  let pool = pf_prop_rules()
  let report = @Testing.check(
    pf_prop_gen(),
    input => {
      let (indices, _, segments, directory) = input
      let path = segments.join("/")
      let outcome = try {
        let make = pf_prop_filter(pool, indices, 0)
        let sel = pf_prop_filter(pool, indices, 1)
        let other = @Data.PathFilter::gitignore("*.x\n!a/*.x\n")
        let consistent = (f : @Data.PathFilter) => {
          let e = f.excludes(path, directory~)
          match f.match_rule(path, directory~) {
            NoMatch => e == f.default_excludes()
            Excluded(_) => e
            Included(_) => !e
          }
        }
        consistent(make) &&
        consistent(sel) &&
        make.restrict(other).excludes(path, directory~) ==
        (make.excludes(path, directory~) || other.excludes(path, directory~)) &&
        // concat with an empty filter of the same default changes nothing
        make.concat(@Data.PathFilter::empty()).excludes(path, directory~) ==
        make.excludes(path, directory~)
      } catch {
        _ => false
      }
      outcome
    },
    runs=2000,
    seed=7UL,
  )
  assert_true(report.is_passed(), msg=@debug.to_string(report))
}
