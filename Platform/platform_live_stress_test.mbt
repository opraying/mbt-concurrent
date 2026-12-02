///|
fn stress_make_payload(size : Int32) -> Bytes {
  let out : Array[Byte] = Array(capacity=size)
  for i = 0; i < size; i = i + 1 {
    out.push(((i * 31 + 7) & 0xFF).to_byte())
  }
  Bytes::from_array(out)
}

///|
fn stress_concat_chunks(chunks : Array[Bytes]) -> Bytes {
  let out : Array[Byte] = []
  for c in chunks {
    for b in c {
      out.push(b)
    }
  }
  Bytes::from_array(out)
}

///|
async test "Live stress: 256 KiB FromBytes/FromString stdin into /bin/cat without pipe deadlock" {
  let spawner = @Platform.ChildProcessSpawner::live()
  let fs = @Platform.FileSystem::live()
  let tmp_dir = match fs.make_temp_directory(prefix="mbt-plat-stdin-stress") {
    Success(d) => d
    other => fail("make_temp_directory failed: \{other}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp_dir, recursive=true, force=true))
  })
  let payload = stress_make_payload(262144)

  // 1) 256 KiB FromBytes -> /bin/cat via spawner.bytes
  let bytes_out = @Async.timeout(@Concurrent.Duration::millis(5000L), () => {
    spawner.bytes(
      @Platform.ChildProcess::make("/bin/cat").stdin(FromBytes(payload)),
    )
  })
  match bytes_out {
    Success(got) => assert_eq(got, payload)
    other => fail("spawner.bytes 256 KiB failed/deadlocked: \{other}")
  }

  // 2) 256 KiB FromBytes -> /bin/cat via spawner.spawn + handle.stdout().run_collect() + handle.exit_code()
  let spawn_out = @Async.timeout(@Concurrent.Duration::millis(5000L), () => {
    let (inner, _) = @Async.with_async_scope(Sequential, 3000, scope => {
      let handle = match
        spawner.spawn(
          @Platform.ChildProcess::make("/bin/cat").stdin(FromBytes(payload)),
          scope,
        ) {
        Success(h) => h
        other => return other.map(_ => (b"", -1))
      }
      let chunks = match handle.stdout().run_collect() {
        Success(cs) => cs
        other => return other.map(_ => (b"", -1))
      }
      let code = match handle.exit_code() {
        Success(c) => c
        other => return other.map(_ => (b"", -1))
      }
      Success((stress_concat_chunks(chunks), code))
    })
    inner
  })
  match spawn_out {
    Success((got, code)) => {
      assert_eq(code, 0)
      assert_eq(got, payload)
    }
    other => fail("spawner.spawn 256 KiB failed/deadlocked: \{other}")
  }

  // 3) 256 KiB FromString -> /bin/cat via spawner.string
  let sb = StringBuilder()
  for i = 0; i < 16384; i = i + 1 {
    sb.write_string("0123456789abcdef\n")
  }
  let big_text = sb.to_string()
  let str_out = @Async.timeout(@Concurrent.Duration::millis(5000L), () => {
    spawner.string(
      @Platform.ChildProcess::make("/bin/cat").stdin(FromString(big_text)),
    )
  })
  assert_eq(str_out, @Concurrent.Outcome::Success(big_text))

  // 4) 256 KiB FromBytes through a 2-stage pipeline (/bin/cat | /bin/cat)
  let piped_out = @Async.timeout(@Concurrent.Duration::millis(5000L), () => {
    let cmd = @Platform.ChildProcess::make("/bin/cat")
      .stdin(FromBytes(payload))
      .pipe_to(@Platform.ChildProcess::make("/bin/cat"))
    spawner.bytes(cmd)
  })
  match piped_out {
    Success(got) => assert_eq(got, payload)
    other => fail("2-stage pipeline 256 KiB failed/deadlocked: \{other}")
  }

  // 5) Small payload with Pipe stdout where caller ONLY calls handle.exit_code()
  let small_exit = @Async.timeout(@Concurrent.Duration::millis(3000L), () => {
    spawner.exit_code(
      @Platform.ChildProcess::make("/bin/cat").stdin(
        FromString("small-payload"),
      ),
    )
  })
  assert_eq(small_exit, @Concurrent.Outcome::Success(0))

  // 6) 256 KiB payload with ToFile stdout where caller ONLY calls spawner.exit_code()
  let out_file = @Platform.Path::posix().join([tmp_dir, "cat-out.bin"][:])
  let file_exit = @Async.timeout(@Concurrent.Duration::millis(5000L), () => {
    spawner.exit_code(
      @Platform.ChildProcess::make("/bin/cat")
      .stdin(FromBytes(payload))
      .stdout(ToFile(out_file)),
    )
  })
  assert_eq(file_exit, @Concurrent.Outcome::Success(0))
  assert_eq(fs.read_file(out_file), @Concurrent.Outcome::Success(payload))
}

///|
async test "Live stress: 3-stage pipeline, Stderr/All piping, file redirects, cwd, and extend_env=false" {
  let spawner = @Platform.ChildProcessSpawner::live()
  let fs = @Platform.FileSystem::live()
  let p = @Platform.Path::posix()
  let tmp_dir = match fs.make_temp_directory(prefix="mbt-plat-pipe-stress") {
    Success(d) => d
    other => fail("make_temp_directory failed: \{other}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp_dir, recursive=true, force=true))
  })

  // 3-stage OS pipeline: printf | tr | wc -l
  let three_stage = @Platform.ChildProcess::make(
      "/usr/bin/printf",
      args=["alpha\nbeta\ngamma\n"][:],
    )
    .pipe_to(
      @Platform.ChildProcess::make("/usr/bin/tr", args=["a-z", "A-Z"][:]),
    )
    .pipe_to(@Platform.ChildProcess::make("/usr/bin/wc", args=["-l"][:]))
  match spawner.string(three_stage) {
    Success(s) => assert_eq(s.trim().to_owned(), "3")
    other => fail("3-stage pipeline failed: \{other}")
  }

  // Stderr piping (from=Stderr)
  let stderr_pipe = @Platform.ChildProcess::make(
    "/bin/sh",
    args=["-c", "printf 'out-ignored'; printf 'err-stream' >&2"][:],
    stdout=Ignore,
  ).pipe_to(
    @Platform.ChildProcess::make("/usr/bin/tr", args=["a-z", "A-Z"][:]),
    from=Stderr,
  )
  assert_eq(
    spawner.string(stderr_pipe),
    @Concurrent.Outcome::Success("ERR-STREAM"),
  )

  // All piping (from=All)
  let all_pipe = @Platform.ChildProcess::make(
    "/bin/sh",
    args=["-c", "printf 'out-line\\n'; printf 'err-line\\n' >&2"][:],
  ).pipe_to(@Platform.ChildProcess::make("/usr/bin/sort"), from=All)
  assert_eq(
    spawner.string(all_pipe),
    @Concurrent.Outcome::Success("err-line\nout-line\n"),
  )

  // FromFile / ToFile / AppendFile
  let in_file = p.join([tmp_dir, "in.txt"][:])
  let out_file = p.join([tmp_dir, "out.txt"][:])
  assert_eq(
    fs.write_file_string(in_file, "first-part-"),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    spawner.exit_code(
      @Platform.ChildProcess::make("/bin/cat")
      .stdin(FromFile(in_file))
      .stdout(ToFile(out_file)),
    ),
    @Concurrent.Outcome::Success(0),
  )
  assert_eq(
    spawner.exit_code(
      @Platform.ChildProcess::make("/bin/cat")
      .stdin(FromString("second-part"))
      .stdout(AppendFile(out_file)),
    ),
    @Concurrent.Outcome::Success(0),
  )
  assert_eq(
    fs.read_file_string(out_file),
    @Concurrent.Outcome::Success("first-part-second-part"),
  )

  // cwd propagation
  let real_tmp = match fs.real_path(tmp_dir) {
    Success(r) => r
    other => fail("real_path failed: \{other}")
  }
  match spawner.string(@Platform.ChildProcess::make("/bin/pwd").cwd(real_tmp)) {
    Success(wd) => assert_eq(wd.trim().to_owned(), real_tmp)
    other => fail("pwd with cwd failed: \{other}")
  }

  // extend_env=false isolation
  let isolated = @Platform.ChildProcess::make("/usr/bin/env").with_env(
    [("MBT_ISOLATED_KEY", "isolated-42")][:],
    extend_env=false,
  )
  match spawner.string(isolated) {
    Success(env_out) => {
      assert_true(env_out.contains("MBT_ISOLATED_KEY=isolated-42"))
      assert_false(env_out.contains("HOME="))
      assert_false(env_out.contains("PATH="))
    }
    other => fail("isolated env failed: \{other}")
  }
}

///|
async test "Live stress: SigKill terminates SIGTERM-ignoring child promptly" {
  let spawner = @Platform.ChildProcessSpawner::live()
  let (res, _) = @Async.with_async_scope(Sequential, 3000, scope => {
    let handle = match
      spawner.spawn(
        @Platform.ChildProcess::make(
          "/bin/sh",
          args=["-c", "trap '' TERM; exec sleep 30"][:],
          stdout=Ignore,
          stderr=Ignore,
        ),
        scope,
      ) {
      Success(h) => h
      other => return other.map(_ => (0L, 0, true))
    }
    @async.sleep(30)
    guard handle.is_running() is Success(true) else {
      return Success((-1L, 0, true))
    }
    let t0 = @async.now()
    match handle.kill(signal=SigKill) {
      Success(_) => ()
      other => return other.map(_ => (-1L, 0, true))
    }
    let elapsed = @async.now() - t0
    let running_after = match handle.is_running() {
      Success(r) => r
      other => return other.map(_ => (-1L, 0, true))
    }
    let code = match handle.exit_code() {
      Success(c) => c
      other => return other.map(_ => (-1L, 0, true))
    }
    Success((elapsed, code, running_after))
  })
  match res {
    Success((elapsed, code, running_after)) => {
      // SIGKILL must not wait out the trapped 30s sleep; the bound only catches hangs
      assert_true(elapsed >= 0L && elapsed < 10000L)
      assert_true(code != 0)
      assert_false(running_after)
    }
    other => fail("SigKill stress test failed: \{other}")
  }
}

///|
async test "Live stress: FileSystem::watch receives live OS event under timeout with scoped cleanup" {
  let fs = @Platform.FileSystem::live()
  let p = @Platform.Path::posix()
  let tmp_dir = match fs.make_temp_directory(prefix="mbt-plat-watch") {
    Success(d) => d
    other => fail("make_temp_directory failed: \{other}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp_dir, recursive=true, force=true))
  })

  let watched = @Async.timeout(@Concurrent.Duration::millis(20000L), () => {
    let collected : Ref[
      @Concurrent.Outcome[Array[@Platform.WatchEvent], @Platform.PlatformError],
    ] = { val: Success([]), }
    let target_file = p.join([tmp_dir, "watched.txt"][:])
    @async.with_task_group(group => {
      // keep producing events until the watcher (whose setup time varies under
      // load) has reported one, instead of a fixed create/modify/remove script
      group.spawn_bg(no_wait=true, allow_failure=true, () => {
        let mut round = 0
        while true {
          @async.sleep(50)
          ignore(fs.write_file_string(target_file, "round-\{round}"))
          @async.sleep(50)
          ignore(fs.remove(target_file, force=true))
          round = round + 1
        }
      })
      collected.val = fs.watch(tmp_dir).take(1).run_collect()
    }) catch {
      err =>
        return Failure(
          @Platform.PlatformError::from_error(
            err,
            module_name="FileSystem",
            method_name="watch",
          ),
        )
    }
    collected.val
  })
  match watched {
    Success(events) => assert_eq(events.length(), 1)
    other => fail("FileSystem::watch failed/timed out: \{other}")
  }
}

///|
async test "Live stress: symlink, lstat vs stat, real_path, birthtime, chmod, access, sparse IO, negative truncate, and advisory file locks" {
  let fs = @Platform.FileSystem::live()
  let p = @Platform.Path::posix()
  let tmp_dir = match fs.make_temp_directory(prefix="mbt-plat-fs-stress") {
    Success(d) => d
    other => fail("make_temp_directory failed: \{other}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp_dir, recursive=true, force=true))
  })

  // Symlink, lstat vs stat, real_path, birthtime
  let target = p.join([tmp_dir, "target.txt"][:])
  let link = p.join([tmp_dir, "link.txt"][:])
  assert_eq(
    fs.write_file_string(target, "payload"),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(fs.symlink(target, link), @Concurrent.Outcome::Success(()))

  let linfo = match fs.lstat(link) {
    Success(i) => i
    other => fail("lstat failed: \{other}")
  }
  assert_eq(linfo.file_type, @Platform.FileType::SymbolicLink)

  let sinfo = match fs.stat(link) {
    Success(i) => i
    other => fail("stat failed: \{other}")
  }
  assert_eq(sinfo.file_type, @Platform.FileType::File)
  assert_eq(sinfo.size, 7L)
  assert_true(sinfo.mtime is Some(_))
  assert_true(sinfo.atime is Some(_))
  assert_true(sinfo.birthtime is Some(_))

  let r_link = match fs.real_path(link) {
    Success(r) => r
    other => fail("real_path(link) failed: \{other}")
  }
  let r_target = match fs.real_path(target) {
    Success(r) => r
    other => fail("real_path(target) failed: \{other}")
  }
  assert_eq(r_link, r_target)

  // chmod + access (readable & writable)
  assert_eq(fs.chmod(target, 0o444), @Concurrent.Outcome::Success(()))
  assert_eq(fs.access(target, readable=true), @Concurrent.Outcome::Success(()))
  assert_eq(fs.chmod(target, 0o644), @Concurrent.Outcome::Success(()))
  assert_eq(
    fs.access(target, readable=true, writable=true),
    @Concurrent.Outcome::Success(()),
  )

  // Sparse write_at/read_at at offset 65536L + open File::stat birthtime + negative truncate
  let sparse_path = p.join([tmp_dir, "sparse.bin"][:])
  let (sparse_ok, _) = @Async.with_async_scope(Sequential, 3000, scope => {
    let f = match fs.open(sparse_path, scope, flag=WPlus) {
      Success(h) => h
      other => return other.map(_ => false)
    }
    guard f.seek(65536L, Start) is Success(65536L) else {
      return Success(false)
    }
    guard f.write_all(b"SPARSE"[:]) is Success(_) else { return Success(false) }
    guard f.stat() is Success(info) else { return Success(false) }
    guard info.size == 65542L && info.birthtime is Some(_) else {
      return Success(false)
    }
    guard f.read_alloc(6, position=65536L) is Success(Some(tail)) else {
      return Success(false)
    }
    guard tail == b"SPARSE" else { return Success(false) }
    guard f.read_alloc(4, position=0L) is Success(Some(head)) else {
      return Success(false)
    }
    guard head == b"\x00\x00\x00\x00" else { return Success(false) }
    guard f.truncate(length=-5L) is Failure(BadArgument(..)) else {
      return Success(false)
    }
    Success(true)
  })
  assert_eq(sparse_ok, @Concurrent.Outcome::Success(true))
  assert_true(fs.truncate(sparse_path, length=-1L) is Failure(BadArgument(..)))

  // Advisory locks on two open handles to the same temp file
  let lock_path = p.join([tmp_dir, "lock.dat"][:])
  assert_eq(
    fs.write_file_string(lock_path, "lock-data"),
    @Concurrent.Outcome::Success(()),
  )
  let (lock_ok, _) = @Async.with_async_scope(Sequential, 3000, scope => {
    let h1 = match fs.open(lock_path, scope, flag=RPlus) {
      Success(h) => h
      other => return other.map(_ => false)
    }
    let h2 = match fs.open(lock_path, scope, flag=RPlus) {
      Success(h) => h
      other => return other.map(_ => false)
    }
    // Exclusive blocks second exclusive & shared
    guard h1.try_lock(mode=Exclusive) is Success(true) else {
      return Success(false)
    }
    guard h2.try_lock(mode=Exclusive) is Success(false) else {
      return Success(false)
    }
    guard h2.try_lock(mode=Shared) is Success(false) else {
      return Success(false)
    }
    // Unlock releases
    guard h1.unlock() is Success(_) else { return Success(false) }
    guard h2.try_lock(mode=Exclusive) is Success(true) else {
      return Success(false)
    }
    guard h2.unlock() is Success(_) else { return Success(false) }
    // Shared allows concurrent shared
    guard h1.try_lock(mode=Shared) is Success(true) else {
      return Success(false)
    }
    guard h2.try_lock(mode=Shared) is Success(true) else {
      return Success(false)
    }
    guard h1.unlock() is Success(_) else { return Success(false) }
    guard h2.unlock() is Success(_) else { return Success(false) }
    // with_lock holds exclusive during callback and always releases afterward
    let with_res = h1.with_lock(mode=Exclusive, () => {
      guard h2.try_lock(mode=Exclusive) is Success(false) else {
        return Success(0)
      }
      Success(77)
    })
    guard with_res is Success(77) else { return Success(false) }
    guard h2.try_lock(mode=Exclusive) is Success(true) else {
      return Success(false)
    }
    guard h2.unlock() is Success(_) else { return Success(false) }
    Success(true)
  })
  assert_eq(lock_ok, @Concurrent.Outcome::Success(true))
}

///|
async test "Live stress: 20 concurrent fibers updating key_value_store_file_system with zero tmp leftovers" {
  let fs = @Platform.FileSystem::live()
  let p = @Platform.Path::posix()
  let tmp_dir = match fs.make_temp_directory(prefix="mbt-plat-kv-stress") {
    Success(d) => d
    other => fail("make_temp_directory failed: \{other}")
  }
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp_dir, recursive=true, force=true))
  })

  let kv_dir = p.join([tmp_dir, "kv"][:])
  let kv = match @Platform.key_value_store_file_system(fs, kv_dir) {
    Success(s) => s
    other => fail("key_value_store_file_system failed: \{other.map(_ => ())}")
  }

  let tasks : Array[
    async () -> @Concurrent.Outcome[Unit, @Persistence.StoreError],
  ] = []
  for worker = 0; worker < 20; worker = worker + 1 {
    let id = worker
    tasks.push(() => {
      let key = "worker-\{id}"
      for step = 0; step < 5; step = step + 1 {
        let val = if step == 4 { "final-\{id}" } else { "step-\{id}-\{step}" }
        match kv.set(key, val) {
          Success(_) => ()
          other => return other
        }
      }
      kv.set("shared", "from-\{id}")
    })
  }
  match @Async.all_concurrent(tasks[:], concurrency=Unbounded) {
    Success(results) => assert_eq(results.length(), 20)
    other => fail("concurrent KV updates failed: \{other}")
  }

  for worker = 0; worker < 20; worker = worker + 1 {
    assert_eq(
      kv.get("worker-\{worker}"),
      @Concurrent.Outcome::Success(Some("final-\{worker}")),
    )
  }
  match kv.get("shared") {
    Success(Some(v)) => assert_true(v.has_prefix("from-"))
    other => fail("expected shared key value, got \{other}")
  }

  let raw_files = match fs.read_directory(kv_dir) {
    Success(files) => files
    other => fail("read_directory failed: \{other}")
  }
  assert_eq(raw_files.length(), 21)
  for f in raw_files {
    assert_false(f.has_prefix(".kv-tmp-"))
    assert_false(f.contains(".tmp"))
  }
}
