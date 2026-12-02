///|
/// Expected values below were produced by Node's `path.posix` (the reference the
/// `Path` service ports), so every row is an exact parity check.
test "Path matches Node path.posix: normalize, join, resolve, relative" {
  let p = @Platform.Path::posix(cwd=() => "/work")
  assert_eq(p.normalize(""), ".")
  assert_eq(p.normalize("/foo/bar//baz/asdf/quux/.."), "/foo/bar/baz/asdf")
  assert_eq(p.normalize("./fixtures///b/../b/c.js"), "fixtures/b/c.js")
  assert_eq(p.normalize("/foo/../../../bar"), "/bar")
  assert_eq(p.normalize("a//b//../b"), "a/b")
  assert_eq(p.normalize("a//b//./c"), "a/b/c")
  assert_eq(p.normalize("a//b//."), "a/b")
  assert_eq(p.normalize("/a/b/c/../../../x/y/z"), "/x/y/z")
  assert_eq(p.normalize("///..//./foo/.//bar"), "/foo/bar")
  assert_eq(p.normalize("bar/foo../../"), "bar/")
  assert_eq(p.normalize("bar/foo../.."), "bar")
  assert_eq(p.normalize("bar/foo../../baz"), "bar/baz")
  assert_eq(p.normalize("bar/foo../"), "bar/foo../")
  assert_eq(p.normalize("bar/foo.."), "bar/foo..")
  assert_eq(p.normalize("../foo../../../bar"), "../../bar")
  assert_eq(p.normalize("../.../.././.../../../bar"), "../../bar")
  assert_eq(p.normalize("../../../foo/../../../bar"), "../../../../../bar")
  assert_eq(
    p.normalize("../../../foo/../../../bar/../../"),
    "../../../../../../",
  )
  assert_eq(p.normalize("../foobar/barfoo/foo/../../../bar/../../"), "../../")
  assert_eq(
    p.normalize("../.../../foobar/../../../bar/../../baz"),
    "../../../../baz",
  )
  assert_eq(p.normalize("foo/bar\\baz"), "foo/bar\\baz")
  assert_eq(p.normalize("/"), "/")
  assert_eq(p.normalize("//"), "/")
  assert_eq(p.normalize("./"), "./")
  assert_eq(p.normalize(".."), "..")
  assert_eq(p.normalize("../"), "../")
  assert_eq(p.normalize("ü/../é/./ñ"), "é/ñ")
  assert_eq(p.normalize("/a/b/../../.."), "/")
  assert_eq(p.normalize("a/.."), ".")
  assert_eq(p.normalize("a/../"), "./")
  assert_eq(p.normalize(".//."), ".")
  assert_eq(p.normalize("a/./b/."), "a/b")
  assert_eq(p.join([".", "x/b", "..", "/b/c.js"][:]), "x/b/c.js")
  assert_eq(p.join([][:]), ".")
  assert_eq(p.join(["/.", "x/b", "..", "/b/c.js"][:]), "/x/b/c.js")
  assert_eq(p.join(["/foo", "../../../bar"][:]), "/bar")
  assert_eq(p.join(["foo", "../../../bar"][:]), "../../bar")
  assert_eq(p.join(["foo/", "../../../bar"][:]), "../../bar")
  assert_eq(p.join(["foo/x", "../../../bar"][:]), "../bar")
  assert_eq(p.join(["./", "..", "/"][:]), "../")
  assert_eq(p.join(["", ""][:]), ".")
  assert_eq(p.join([" /foo"][:]), " /foo")
  assert_eq(p.join(["/", "/", "/"][:]), "/")
  assert_eq(p.join(["a", ""][:]), "a")
  assert_eq(p.join(["", "/b"][:]), "/b")
  assert_eq(p.join(["a/", "/b/"][:]), "a/b/")
  assert_eq(p.resolve(["/var/lib", "../", "file/"][:]), "/var/file")
  assert_eq(p.resolve(["/var/lib", "/../", "file/"][:]), "/file")
  assert_eq(p.resolve(["a/b/c/", "../../.."][:]), "/work")
  assert_eq(p.resolve(["."][:]), "/work")
  assert_eq(p.resolve(["/some/dir", ".", "/absolute/"][:]), "/absolute")
  assert_eq(
    p.resolve(["/foo/tmp.3/", "../tmp.3/cycles/root.js"][:]),
    "/foo/tmp.3/cycles/root.js",
  )
  assert_eq(p.resolve([][:]), "/work")
  assert_eq(p.resolve(["", ""][:]), "/work")
  assert_eq(p.resolve(["x", "", "y/"][:]), "/work/x/y")
  assert_eq(p.relative("/var/lib", "/var"), "..")
  assert_eq(p.relative("/var/lib", "/bin"), "../../bin")
  assert_eq(p.relative("/var/lib", "/var/lib"), "")
  assert_eq(p.relative("/var/lib", "/var/apache"), "../apache")
  assert_eq(p.relative("/var/", "/var/lib"), "lib")
  assert_eq(p.relative("/", "/var/lib"), "var/lib")
  assert_eq(
    p.relative("/foo/test", "/foo/test/bar/package.json"),
    "bar/package.json",
  )
  assert_eq(p.relative("/Users/a/web/b/test/mails", "/Users/a/web/b"), "../..")
  assert_eq(p.relative("/foo/bar/baz-quux", "/foo/bar/baz"), "../baz")
  assert_eq(p.relative("/foo/bar/baz", "/foo/bar/baz-quux"), "../baz-quux")
  assert_eq(p.relative("/baz-quux", "/baz"), "../baz")
  assert_eq(p.relative("/baz", "/baz-quux"), "../baz-quux")
  assert_eq(p.relative("/page1/page2/foo", "/"), "../../..")
  assert_eq(p.relative("a/b", "a/c"), "../c")
  assert_eq(p.relative("/var/lib", "/var/lib/"), "")
}

///|
test "Path matches Node path.posix: dirname, basename, extname, parse" {
  let p = @Platform.Path::posix(cwd=() => "/work")
  assert_eq(p.dirname("/a/b/"), "/a")
  assert_eq(p.dirname("/a/b"), "/a")
  assert_eq(p.dirname("/a"), "/")
  assert_eq(p.dirname(""), ".")
  assert_eq(p.dirname("/"), "/")
  assert_eq(p.dirname("////"), "/")
  assert_eq(p.dirname("//a"), "//")
  assert_eq(p.dirname("foo"), ".")
  assert_eq(p.dirname("a/b"), "a")
  assert_eq(p.dirname("a//b//"), "a/")
  assert_eq(p.dirname("/a//b"), "/a/")
  assert_eq(p.basename("/aaa/bbb", suffix="/bbb"), "bbb")
  assert_eq(p.basename("a/bbb", suffix="bbb"), "bbb")
  assert_eq(p.basename("/aaa/bbb", suffix="bbb"), "bbb")
  assert_eq(p.basename("/aaa/bbb//", suffix="bbb"), "bbb")
  assert_eq(p.basename("/aaa/bbb", suffix="bb"), "b")
  assert_eq(p.basename("/aaa/bbb", suffix="b"), "bb")
  assert_eq(p.basename("/aaa/bbb"), "bbb")
  assert_eq(p.basename("/aaa/"), "aaa")
  assert_eq(p.basename("/aaa/b"), "b")
  assert_eq(p.basename("//a"), "a")
  assert_eq(p.basename("basename.ext", suffix=".ext"), "basename")
  assert_eq(p.basename("file.js", suffix=".js"), "file")
  assert_eq(p.basename(".js", suffix=".js"), "")
  assert_eq(p.basename("js", suffix=".js"), "js")
  assert_eq(p.basename("file", suffix=".js"), "file")
  assert_eq(p.basename("file.js.old", suffix=".js.old"), "file")
  assert_eq(p.basename("a", suffix="a"), "")
  assert_eq(p.basename("file.js"), "file.js")
  assert_eq(p.basename(""), "")
  assert_eq(p.basename("/"), "")
  assert_eq(p.basename("aaa/bbb", suffix="a/bbb"), "bbb")
  assert_eq(p.extname(""), "")
  assert_eq(p.extname("/path/to/file"), "")
  assert_eq(p.extname("/path/to/file.ext"), ".ext")
  assert_eq(p.extname("/path.to/file.ext"), ".ext")
  assert_eq(p.extname("/path.to/file"), "")
  assert_eq(p.extname("/path.to/.file"), "")
  assert_eq(p.extname("/path.to/.file.ext"), ".ext")
  assert_eq(p.extname("/path/to/f.ext"), ".ext")
  assert_eq(p.extname("/path/to/..ext"), ".ext")
  assert_eq(p.extname("/path/to/.."), "")
  assert_eq(p.extname("file"), "")
  assert_eq(p.extname("file.ext"), ".ext")
  assert_eq(p.extname(".file"), "")
  assert_eq(p.extname(".file.ext"), ".ext")
  assert_eq(p.extname("/file"), "")
  assert_eq(p.extname("/file.ext"), ".ext")
  assert_eq(p.extname("/.file"), "")
  assert_eq(p.extname("/.file.ext"), ".ext")
  assert_eq(p.extname(".path/file.ext"), ".ext")
  assert_eq(p.extname("file.ext.ext"), ".ext")
  assert_eq(p.extname("file."), ".")
  assert_eq(p.extname("."), "")
  assert_eq(p.extname("./"), "")
  assert_eq(p.extname(".file."), ".")
  assert_eq(p.extname(".file.."), ".")
  assert_eq(p.extname(".."), "")
  assert_eq(p.extname("../"), "")
  assert_eq(p.extname("..file.ext"), ".ext")
  assert_eq(p.extname("..file"), ".file")
  assert_eq(p.extname("..file."), ".")
  assert_eq(p.extname("..file.."), ".")
  assert_eq(p.extname("..."), ".")
  assert_eq(p.extname("...ext"), ".ext")
  assert_eq(p.extname("...."), ".")
  assert_eq(p.extname("file.ext/"), ".ext")
  assert_eq(p.extname("file.ext//"), ".ext")
  assert_eq(p.extname("file/"), "")
  assert_eq(p.extname("file//"), "")
  assert_eq(p.extname("file./"), ".")
  assert_eq(p.extname("file.//"), ".")
  assert_eq(p.parse("/home/user/dir/file.txt"), {
    root: "/",
    dir: "/home/user/dir",
    base: "file.txt",
    ext: ".txt",
    name: "file",
  })
  assert_eq(p.parse("./file"), {
    root: "",
    dir: ".",
    base: "file",
    ext: "",
    name: "file",
  })
  assert_eq(p.parse("/"), { root: "/", dir: "/", base: "", ext: "", name: "", })
  assert_eq(p.parse("//"), { root: "/", dir: "/", base: "", ext: "", name: "", })
  assert_eq(p.parse("/foo/bar.baz/"), {
    root: "/",
    dir: "/foo",
    base: "bar.baz",
    ext: ".baz",
    name: "bar",
  })
  assert_eq(p.parse("."), { root: "", dir: "", base: ".", ext: "", name: ".", })
  assert_eq(p.parse(".."), {
    root: "",
    dir: "",
    base: "..",
    ext: "",
    name: "..",
  })
  assert_eq(p.parse("a.b.c"), {
    root: "",
    dir: "",
    base: "a.b.c",
    ext: ".c",
    name: "a.b",
  })
  assert_eq(p.parse("/.bashrc"), {
    root: "/",
    dir: "/",
    base: ".bashrc",
    ext: "",
    name: ".bashrc",
  })
  assert_eq(p.parse("dir/"), {
    root: "",
    dir: "",
    base: "dir",
    ext: "",
    name: "dir",
  })
  assert_eq(p.parse("x/y.z/"), {
    root: "",
    dir: "x",
    base: "y.z",
    ext: ".z",
    name: "y",
  })
}
