///|
async test "FileSystem::live CRUD, File handle, Stream/Sink, and scoped temp cleanup" {
  let fs = @Platform.FileSystem::live()
  let tmp_dir = match fs.make_temp_directory(prefix="mbt-platform-fs") {
    Success(d) => d
    other => fail("make_temp_directory failed: \{other}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp_dir, recursive=true, force=true))
  })

  let p = @Platform.Path::posix()
  let sub = p.join([tmp_dir, "nested", "dir"][:])
  assert_eq(
    fs.make_directory(sub, recursive=true),
    @Concurrent.Outcome::Success(()),
  )
  let file_path = p.join([sub, "sample.txt"][:])
  assert_eq(
    fs.write_file_string(file_path, "hello"),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(fs.append(file_path, b" live"[:]), @Concurrent.Outcome::Success(()))
  assert_eq(
    fs.read_file_string(file_path),
    @Concurrent.Outcome::Success("hello live"),
  )

  // Positioned File handle read/write/seek/sync
  let (file_out, _) = @Async.with_async_scope(Sequential, 2000, scope => {
    let f = match fs.open(file_path, scope, flag=RPlus) {
      Success(h) => h
      other => return other.map(_ => "")
    }
    ignore(f.seek(6L, Start))
    ignore(f.write_all(b"LIVE"[:]))
    ignore(f.sync())
    ignore(f.seek(0L, Start))
    match f.read_alloc(32) {
      Success(Some(bytes)) => Success(@utf8.decode_lossy(bytes[:]))
      Success(None) => Success("")
      other => other.map(_ => "")
    }
  })
  assert_eq(file_out, @Concurrent.Outcome::Success("hello LIVE"))

  // Stream -> Sink roundtrip on live FS
  let copy_path = p.join([tmp_dir, "streamed.txt"][:])
  assert_eq(
    fs.stream(file_path, chunk_size=4).run(fs.sink(copy_path)),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    fs.read_file_string(copy_path),
    @Concurrent.Outcome::Success("hello LIVE"),
  )

  // Truncate
  assert_eq(fs.truncate(copy_path, length=5L), @Concurrent.Outcome::Success(()))
  assert_eq(
    fs.read_file_string(copy_path),
    @Concurrent.Outcome::Success("hello"),
  )

  // Scoped temp directory automatically removed on scope close
  let scoped_dir_ref = Ref("")
  let (scoped_ok, _) = @Async.with_async_scope(Sequential, 2000, scope => {
    match fs.make_temp_directory_scoped(scope, directory=tmp_dir, prefix="sc") {
      Success(d) => {
        scoped_dir_ref.val = d
        ignore(fs.write_file_string(p.join([d, "x.txt"][:]), "1"))
        fs.exists(p.join([d, "x.txt"][:]))
      }
      other => other.map(_ => false)
    }
  })
  assert_eq(scoped_ok, @Concurrent.Outcome::Success(true))
  assert_eq(fs.exists(scoped_dir_ref.val), @Concurrent.Outcome::Success(false))
}

///|
async test "Live atomic file-system KeyValueStore and dotenv loader" {
  let fs = @Platform.FileSystem::live()
  let tmp_dir = match fs.make_temp_directory(prefix="mbt-platform-kv") {
    Success(d) => d
    other => fail("make_temp_directory failed: \{other}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp_dir, recursive=true, force=true))
  })

  let p = @Platform.Path::posix()
  let kv_dir = p.join([tmp_dir, "store"][:])
  let kv = match @Platform.key_value_store_file_system(fs, kv_dir) {
    Success(s) => s
    other => fail("key_value_store_file_system failed: \{other.map(_ => ())}")
  }
  assert_eq(kv.set("alpha", "1"), @Concurrent.Outcome::Success(()))
  assert_eq(kv.set("alpha", "2"), @Concurrent.Outcome::Success(()))
  assert_eq(kv.set("nested/key:1", "val"), @Concurrent.Outcome::Success(()))
  assert_eq(kv.get("alpha"), @Concurrent.Outcome::Success(Some("2")))
  assert_eq(kv.get("nested/key:1"), @Concurrent.Outcome::Success(Some("val")))
  assert_eq(kv.keys(), @Concurrent.Outcome::Success(["alpha", "nested/key:1"]))
  // Verify no leftover temp files in directory
  let raw_files = match fs.read_directory(kv_dir) {
    Success(files) => files
    other => fail("read_directory failed: \{other}")
  }
  assert_eq(raw_files.length(), 2)
  assert_eq(kv.remove("alpha"), @Concurrent.Outcome::Success(true))
  assert_eq(kv.clear(), @Concurrent.Outcome::Success(()))
  assert_eq(kv.keys(), @Concurrent.Outcome::Success([]))

  // Real .env file on disk
  let env_path = p.join([tmp_dir, ".env"][:])
  assert_eq(
    fs.write_file_string(env_path, "APP_NAME=concurrent\nAPP_PORT=9090\n"),
    @Concurrent.Outcome::Success(()),
  )
  let provider = match
    @Platform.config_provider_from_dot_env_file(fs, path=env_path) {
    Success(pr) => pr
    other =>
      fail("config_provider_from_dot_env_file failed: \{other.map(_ => ())}")
  }
  assert_eq(provider.load(@Config.Config::string("APP_NAME")), Ok("concurrent"))
  assert_eq(provider.load(@Config.Config::port("APP_PORT")), Ok(9090))
}

///|
async test "ChildProcessSpawner::live stdout, exit_code, env, stdin, pipe_to, and cancellation kills child" {
  let spawner = @Platform.ChildProcessSpawner::live()

  // Basic stdout + exit code
  let out = spawner.string(
    @Platform.ChildProcess::make("/bin/echo", args=["hello-live"][:]),
  )
  assert_eq(out, @Concurrent.Outcome::Success("hello-live\n"))
  let code_ok = spawner.exit_code(@Platform.ChildProcess::make("/usr/bin/true"))
  assert_eq(code_ok, @Concurrent.Outcome::Success(0))
  let code_fail = spawner.exit_code(
    @Platform.ChildProcess::make("/usr/bin/false"),
  )
  assert_eq(code_fail, @Concurrent.Outcome::Success(1))

  // Env propagation via /bin/sh
  let env_cmd = @Platform.ChildProcess::make(
    "/bin/sh",
    args=["-c", "printf '%s' \"$MBT_PLAT_VAR\""][:],
  ).env("MBT_PLAT_VAR", "ok-env")
  assert_eq(spawner.string(env_cmd), @Concurrent.Outcome::Success("ok-env"))

  // Inline stdin feeding cat
  let cat_cmd = @Platform.ChildProcess::make("/bin/cat").stdin(
    FromString("line1\nline2\n"),
  )
  assert_eq(
    spawner.lines(cat_cmd),
    @Concurrent.Outcome::Success(["line1", "line2"]),
  )

  // OS pipeline via pipe_to
  let piped = @Platform.ChildProcess::make(
    "/usr/bin/printf",
    args=["alpha\nbeta\ngamma\n"][:],
  ).pipe_to(@Platform.ChildProcess::make("/usr/bin/grep", args=["beta"][:]))
  assert_eq(spawner.string(piped), @Concurrent.Outcome::Success("beta\n"))

  // Cancellation kills a long-running child process promptly and leaves no survivor
  let child_pid = Ref(0)
  let t0 = @async.now()
  let cancelled_out = @Async.timeout(@Concurrent.Duration::millis(150L), () => {
    let (inner, _) = @Async.with_async_scope(Sequential, 2000, scope => {
      match
        spawner.spawn(
          @Platform.ChildProcess::make("/bin/sleep", args=["30"][:]),
          scope,
        ) {
        Success(handle) => {
          child_pid.val = handle.pid()
          handle.exit_code()
        }
        other => other.map(_ => 0)
      }
    })
    inner
  })
  let elapsed = @async.now() - t0
  assert_true(cancelled_out.is_interrupted())
  assert_true(elapsed < 5000L)
  assert_true(child_pid.val > 0)

  // Verify the child PID is dead (`kill -0 <pid>` exits non-zero)
  let probe = spawner.exit_code(
    @Platform.ChildProcess::make(
      "/bin/kill",
      args=["-0", child_pid.val.to_string()][:],
      stderr=Ignore,
    ),
  )
  match probe {
    Success(code) => assert_true(code != 0)
    other => fail("expected kill -0 probe to complete, got \{other}")
  }
}
