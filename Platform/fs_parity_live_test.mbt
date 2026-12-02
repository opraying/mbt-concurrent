///|
async test "FileSystem parity suite: live backend (same assertions as memory)" {
  let fs = @Platform.FileSystem::live()
  let tmp = fsp_ok(fs.make_temp_directory(prefix="mbt-fsp"), "temp root")
  defer @async.protect_from_cancel(() => {
    // Restore permissions the suite may have dropped so cleanup cannot fail.
    ignore(fs.chmod(tmp, 0o755))
    ignore(fs.remove(tmp, recursive=true, force=true))
  })
  // Canonicalise (macOS /tmp is a symlink) so real_path comparisons are exact.
  let root = fsp_ok(fs.real_path(tmp), "real_path temp root")
  // read_link is not exposed by moonbitlang/core/async/fs (live reports Unsupported).
  fsp_run_all(fs, root, has_read_link=false)
  fsp_kind(fs.read_link(root), Unsupported, "live read_link")
}

///|
test "PlatformError::from_error maps raw errno values like Effect's Node mapping" {
  let map = (code : Int32) => {
    @Platform.PlatformError::from_error(
      @os_error.OsError::from_errno(code, context="probe"),
      module_name="FileSystem",
      method_name="probe",
      path_or_descriptor="/p",
    ).kind()
  }
  let mac = @Platform.HostPlatform::current() is MacOS
  assert_eq(map(2), Some(NotFound)) // ENOENT
  assert_eq(map(13), Some(PermissionDenied)) // EACCES
  assert_eq(map(1), Some(PermissionDenied)) // EPERM
  assert_eq(map(17), Some(AlreadyExists)) // EEXIST
  assert_eq(map(20), Some(BadResource)) // ENOTDIR
  assert_eq(map(21), Some(BadResource)) // EISDIR
  assert_eq(map(16), Some(Busy)) // EBUSY
  assert_eq(map(if mac { 66 } else { 39 }), Some(DirectoryNotEmpty)) // ENOTEMPTY
  assert_eq(map(if mac { 62 } else { 40 }), Some(BadResource)) // ELOOP
  assert_eq(map(22), Some(Unknown)) // EINVAL
  let err = @Platform.PlatformError::from_error(
    @os_error.OsError::from_errno(2, context="open"),
    module_name="FileSystem",
    method_name="read_file",
    path_or_descriptor="/missing",
  )
  match err {
    SystemError(syscall~, path_or_descriptor~, module_name~, method_name~, ..) => {
      assert_eq(syscall, Some("open"))
      assert_eq(path_or_descriptor, Some("/missing"))
      assert_eq((module_name, method_name), ("FileSystem", "read_file"))
    }
    other => fail("expected SystemError, got \{other}")
  }
  assert_true(err.is_not_found())
  // Passing a PlatformError through keeps its original attribution
  let original = @Platform.PlatformError::bad_argument(
    module_name="Path",
    method_name="from_file_url",
  )
  assert_eq(
    @Platform.PlatformError::from_error(
      original,
      module_name="X",
      method_name="y",
    ),
    original,
  )
}
