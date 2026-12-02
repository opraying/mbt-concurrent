///|
async test "Wave5 layer_file_system alias provides file-system KeyValueStore" {
  let fs = @Platform.FileSystem::memory()
  let layer = @Platform.layer_file_system("/kv-wave5").provide_merge(fs.layer())
  let (res, _) = @Layer.with_layer(layer, ctx => {
    let kv = ctx.get(@Platform.key_value_store_tag()).unwrap()
    assert_true(kv.set("alpha", "1") is Success(_))
    assert_true(kv.set("beta", "2") is Success(_))
    assert_eq(kv.get("alpha").value_option().unwrap(), Some("1"))
    let ks = kv.keys().value_option().unwrap()
    assert_eq(ks.length(), 2)
    assert_true(ks.contains("alpha"))
    assert_true(ks.contains("beta"))
    @Concurrent.Outcome::Success(true)
  })
  assert_eq(res, @Concurrent.Outcome::Success(true))
}

///|
async test "Wave5 logger_to_file and to_file alias flush lines on scope close and append" {
  let fs = @Platform.FileSystem::memory()
  let scope1 = @Async.AsyncScope::new()
  let log1 = match
    @Platform.logger_to_file(fs, "/app.log", scope1, format=entry => {
      "\{entry.level.as_str()}:\{entry.message}"
    }) {
    Success(l) => l
    other => fail("logger_to_file failed: \{other.exit_status()}")
  }
  log1.info("boot")
  log1.warn("low-disk")
  let cfs1 = scope1.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000)
  assert_eq(cfs1.length(), 0)

  assert_eq(
    fs.read_file_string("/app.log"),
    @Concurrent.Outcome::Success("INFO:boot\nWARN:low-disk\n"),
  )

  // Second scoped logger via #alias(to_file) appends without clobbering existing lines
  let scope2 = @Async.AsyncScope::new()
  let log2 = match
    @Platform.to_file(fs, "/app.log", scope2, format=entry => {
      "\{entry.level.as_str()}:\{entry.message}"
    }) {
    Success(l) => l
    other => fail("to_file failed: \{other.exit_status()}")
  }
  log2.error("timeout")
  let cfs2 = scope2.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000)
  assert_eq(cfs2.length(), 0)

  assert_eq(
    fs.read_file_string("/app.log"),
    @Concurrent.Outcome::Success("INFO:boot\nWARN:low-disk\nERROR:timeout\n"),
  )

  // Failing FileSystem surfaces PlatformError cleanly
  let noop_fs = @Platform.FileSystem::make_noop()
  let scope3 = @Async.AsyncScope::new()
  let failed = @Platform.logger_to_file(noop_fs, "/nope.log", scope3)
  assert_true(failed is Failure(_))
  ignore(scope3.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000))
}
