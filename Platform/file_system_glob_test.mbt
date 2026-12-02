///|
async fn fsg_tree(fs : @Platform.FileSystem, root : String) -> Unit {
  for dir in ["src/lib", "src/.cache", "dist", "logs", "empty"] {
    fsp_ok(fs.make_directory(root + "/" + dir, recursive=true), "mkdir \{dir}")
  }
  for
    file in [
      "src/index.ts", "src/index.test.ts", "src/lib/a.ts", "src/lib/b.js", "src/.cache/x.ts",
      "dist/out.js", "logs/keep.log", "logs/debug.log", "README.md",
    ] {
    fsp_ok(fs.write_file_string(root + "/" + file, file), "write \{file}")
  }
  fsp_ok(fs.symlink(root + "/src", root + "/link"), "symlink link -> src")
}

///|
async fn fsg_glob(
  fs : @Platform.FileSystem,
  root : String,
  filter : @Data.PathFilter,
) -> Array[String] {
  fsp_ok(fs.glob(filter, root~), "glob \{filter}")
}

///|
async fn fsg_suite(fs : @Platform.FileSystem, root : String) -> Unit {
  fsg_tree(fs, root)
  // a selection: directories are walked but only matching paths are results;
  // dot-directories are skipped by wildcards
  assert_eq(fsp_ok(fs.glob_patterns(["src/**/*.ts"], root~), "src ts"), [
    "src/index.test.ts", "src/index.ts", "src/lib/a.ts",
  ])
  assert_eq(
    fsg_glob(
      fs,
      root,
      @Data.PathFilter::select_patterns(["src/**/*.ts"], dot=true),
    ),
    ["src/.cache/x.ts", "src/index.test.ts", "src/index.ts", "src/lib/a.ts"],
  )
  // a selection restricted by an ignore file
  assert_eq(
    fsg_glob(
      fs,
      root,
      @Data.PathFilter::select_patterns(["**/*.ts", "**/*.log"]).restrict(
        @Data.PathFilter::gitignore("*.test.ts\nlogs/*\n!logs/keep.log\n"),
      ),
    ),
    ["logs/keep.log", "src/index.ts", "src/lib/a.ts"],
  )
  // an ignore file alone keeps directories and files; a link is listed but not
  // followed through **
  assert_eq(
    fsg_glob(
      fs,
      root,
      @Data.PathFilter::gitignore("dist/\nlogs/*\n!logs/keep.log\n.*\n"),
    ),
    [
      "README.md", "empty", "link", "logs", "logs/keep.log", "src", "src/index.test.ts",
      "src/index.ts", "src/lib", "src/lib/a.ts", "src/lib/b.js",
    ],
  )
  // explicit segments follow the link
  assert_eq(
    fsg_glob(fs, root, @Data.PathFilter::select_patterns(["link/*.ts"])),
    ["link/index.test.ts", "link/index.ts"],
  )
  assert_eq(
    fsg_glob(fs, root, @Data.PathFilter::select_patterns(["**/*.ts"])),
    ["src/index.test.ts", "src/index.ts", "src/lib/a.ts"],
  )
  // probed literal names that do not exist are skipped
  assert_eq(
    fsg_glob(
      fs,
      root,
      @Data.PathFilter::select_patterns(["missing/x.ts", "README.md"]),
    ),
    ["README.md"],
  )
  // a missing root is an empty result, as in Effect
  assert_eq(
    fsp_ok(fs.glob_patterns(["**"], root=root + "/nope"), "missing root"),
    [],
  )
  // a selection with no including rule prunes at the root
  assert_eq(fsg_glob(fs, root, @Data.PathFilter::select_patterns([])), [])
  // invalid patterns fail with BadArgument instead of aborting
  fsp_bad_argument(fs.glob_patterns(["../x"], root~), "glob ../x")
  fsp_bad_argument(fs.glob_patterns(["/abs/**"], root~), "glob /abs")
}

///|
async test "FileSystem::glob walks the memory backend with PathFilter semantics" {
  let fs = @Platform.FileSystem::memory()
  fsp_ok(fs.make_directory("/w", recursive=true), "mkdir /w")
  fsg_suite(fs, "/w")
  // a pruned root needs no IO at all, even on a file system that fails
  assert_eq(
    @Platform.FileSystem::make_noop().glob(
      @Data.PathFilter::select_patterns([]),
    ),
    Success([]),
  )
}
