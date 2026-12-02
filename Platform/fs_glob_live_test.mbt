///|
async test "FileSystem::glob walks the live backend like the memory backend" {
  let fs = @Platform.FileSystem::live()
  let tmp = fsp_ok(fs.make_temp_directory(prefix="mbt-glob"), "temp root")
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp, recursive=true, force=true))
  })
  let root = fsp_ok(fs.real_path(tmp), "real_path temp root")
  fsg_suite(fs, root)
  // an unreadable subdirectory reached by listing is skipped, not an error
  fsp_ok(fs.make_directory(root + "/locked/inner", recursive=true), "mkdir")
  fsp_ok(fs.write_file_string(root + "/locked/inner/x.ts", "x"), "write")
  fsp_ok(fs.chmod(root + "/locked", 0o000), "chmod 000")
  defer @async.protect_from_cancel(() => {
    ignore(fs.chmod(root + "/locked", 0o755))
  })
  let found = fsp_ok(fs.glob_patterns(["**/x.ts"], root~), "glob locked")
  // root may bypass permissions; either way the walk must not fail
  assert_true(found.is_empty() || found == ["locked/inner/x.ts"])
}
