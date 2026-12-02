///|
/// Declares how the file-backed KeyValueStore treats keys that differ only in
/// case: it follows the volume. The test probes the temp volume first, so it
/// holds on case-insensitive (default macOS APFS) and case-sensitive disks.
async test "KeyValueStore file backend: key case follows the volume's case sensitivity" {
  let fs = @Platform.FileSystem::live()
  let tmp = match fs.make_temp_directory(prefix="mbt-kvcase") {
    Success(p) => p
    _ => fail("temp dir")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp, recursive=true, force=true))
  })
  // Probe: does this volume fold case?
  let probe = tmp + "/probe"
  guard fs.write_file_string(probe, "x") is Success(_) else {
    fail("probe write")
  }
  let case_insensitive = match fs.exists(tmp + "/PROBE") {
    Success(b) => b
    _ => fail("probe exists")
  }
  let dir = tmp + "/kv"
  let store = match @Platform.key_value_store_file_system(fs, dir) {
    Success(s) => s
    _ => fail("open store")
  }
  guard store.set("Key", "upper") is Success(_) else { fail("set Key") }
  guard store.set("key", "lower") is Success(_) else { fail("set key") }
  let upper = match store.get("Key") {
    Success(v) => v
    _ => fail("get Key")
  }
  if case_insensitive {
    // One file: the second write wins for both spellings.
    assert_eq(upper, Some("lower"))
  } else {
    assert_eq(upper, Some("upper"))
  }
  // The memory backend never folds case.
  let mem = match
    @Platform.key_value_store_file_system(@Platform.FileSystem::memory(), "/kv") {
    Success(s) => s
    _ => fail("open memory store")
  }
  guard mem.set("Key", "upper") is Success(_) else { fail("mem set Key") }
  guard mem.set("key", "lower") is Success(_) else { fail("mem set key") }
  assert_eq(mem.get("Key"), Success(Some("upper")))
}
