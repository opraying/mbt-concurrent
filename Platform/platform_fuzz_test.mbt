///|
test "Fuzz: CommandLine::join -> CommandLine::parse POSIX roundtrip (200 runs)" {
  let alphabet : Array[Char] = [
    'a', 'b', 'Z', '0', '9', ' ', '\t', '\n', '\'', '"', '\\', '$', '|', '&', ';',
    '<', '>', '(', ')', '*', '?', '[', ']', '{', '}', '~', '#', '=', '!', '`', ',',
    '.', '/', '-', '_', ':',
  ]
  let char_gen = @Testing.Gen::one_of(alphabet[:])
  let random_word = @Testing.Gen::string_of(char_gen, max_len=14)
  let special_word = @Testing.Gen::one_of(
    [
      "", " ", "'", "\"", "\\", "\\\\", "don't", "$HOME", "$(id)", "a|b&c;d", "FOO=bar",
      "if", "for", "while", "!", "{a,b}", "*.txt", "line1\nline2", "tab\there", "=zsh",
      "~user", "#comment",
    ][:],
  )
  let word_gen = @Testing.Gen::frequency(
    [(3, random_word), (1, special_word)][:],
  )
  let argv_gen = @Testing.Gen::array_of(word_gen, max_len=7)

  let report = @Testing.check(
    argv_gen,
    words => {
      let joined = @Platform.CommandLine::join(words[:], format=Posix) catch {
        _ => return false
      }
      let parsed = @Platform.CommandLine::parse(joined[:]) catch {
        _ => return false
      }
      parsed == words
    },
    runs=200,
    seed=0xC0FFEE123456UL,
  )
  assert_true(report.is_passed())
}

///|
test "Fuzz: Path::posix invariants (join, normalize, resolve, dirname, basename, extname, relative) (200 runs)" {
  let seg_gen = @Testing.Gen::one_of(
    [
      "", ".", "..", "a", "b", "dir", "sub/nested", "foo.txt", "archive.tar.gz",
      ".bashrc", "..hidden", "trailing/", "/abs", "/abs/dir", "file.", "x..y",
    ][:],
  )
  let segs_gen = @Testing.Gen::array_of(seg_gen, max_len=6)
  let pair_gen = @Testing.Gen::zip(segs_gen, segs_gen)
  let p = @Platform.Path::posix(cwd=() => "/work/base")

  let report = @Testing.check(
    pair_gen,
    pair => {
      let (segs_a, segs_b) = pair
      let joined_a = p.join(segs_a[:])
      let joined_b = p.join(segs_b[:])
      if p.normalize(joined_a) != joined_a {
        return false
      }
      if p.normalize(p.normalize(joined_b)) != p.normalize(joined_b) {
        return false
      }
      let res_a = p.resolve(segs_a[:])
      let res_b = p.resolve(segs_b[:])
      if !p.is_absolute(res_a) || !p.is_absolute(res_b) {
        return false
      }
      if p.resolve([res_a][:]) != res_a || p.normalize(res_a) != res_a {
        return false
      }
      if res_a != "/" && res_a.has_suffix("/") {
        return false
      }
      if p.relative(res_a, res_a) != "" {
        return false
      }
      let rel = p.relative(res_a, res_b)
      if p.resolve([res_a, rel][:]) != res_b {
        return false
      }
      if res_a != "/" {
        let dir = p.dirname(res_a)
        let base = p.basename(res_a)
        let ext = p.extname(res_a)
        if base.is_empty() || base.contains("/") {
          return false
        }
        if p.join([dir, base][:]) != res_a {
          return false
        }
        if !ext.is_empty() {
          if !ext.has_prefix(".") || !base.has_suffix(ext) {
            return false
          }
          if p.basename(res_a, suffix=ext) + ext != base {
            return false
          }
        }
        if p.format(p.parse(res_a)) != res_a {
          return false
        }
      }
      true
    },
    runs=200,
    seed=0xA11CE789UL,
  )
  assert_true(report.is_passed())
}

///|
async test "Cross-target: FileSystem::memory advisory locks, FileLockMode Show, negative truncate, and ChildProcessSpawner::bytes" {
  // FileLockMode Show
  assert_eq(@Platform.FileLockMode::Shared.to_string(), "Shared")
  assert_eq(@Platform.FileLockMode::Exclusive.to_string(), "Exclusive")

  // In-memory advisory locking across two handles
  let fs = @Platform.FileSystem::memory()
  assert_eq(
    fs.write_file_string("/tmp/mem-lock.txt", "hello"),
    @Concurrent.Outcome::Success(()),
  )
  assert_true(
    fs.truncate("/tmp/mem-lock.txt", length=-3L) is Failure(BadArgument(..)),
  )

  let (lock_ok, _) = @Async.with_async_scope(Sequential, 2000, scope => {
    let h1 = match fs.open("/tmp/mem-lock.txt", scope, flag=RPlus) {
      Success(h) => h
      other => return other.map(_ => false)
    }
    let h2 = match fs.open("/tmp/mem-lock.txt", scope, flag=RPlus) {
      Success(h) => h
      other => return other.map(_ => false)
    }
    guard h1.truncate(length=-1L) is Failure(BadArgument(..)) else {
      return Success(false)
    }
    // Exclusive blocks Exclusive and Shared
    guard h1.try_lock(mode=Exclusive) is Success(true) else {
      return Success(false)
    }
    guard h2.try_lock(mode=Exclusive) is Success(false) else {
      return Success(false)
    }
    guard h2.try_lock(mode=Shared) is Success(false) else {
      return Success(false)
    }
    // Blocking lock waits until h1 unlocks
    let acquired_after_unlock = Ref(false)
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        @async.sleep(20)
        ignore(h1.unlock())
      })
      guard h2.lock(mode=Exclusive) is Success(_) else { () }
      acquired_after_unlock.val = true
    }) catch {
      _ => return Success(false)
    }
    guard acquired_after_unlock.val else { return Success(false) }
    guard h1.try_lock(mode=Exclusive) is Success(false) else {
      return Success(false)
    }
    guard h2.unlock() is Success(_) else { return Success(false) }

    // Shared allows concurrent shared, blocks exclusive
    guard h1.try_lock(mode=Shared) is Success(true) else {
      return Success(false)
    }
    guard h2.try_lock(mode=Shared) is Success(true) else {
      return Success(false)
    }
    guard h1.unlock() is Success(_) else { return Success(false) }
    guard h2.unlock() is Success(_) else { return Success(false) }

    // with_lock releases even when callback returns Failure
    let fail_res = h1.with_lock(mode=Exclusive, () => {
      guard h2.try_lock(mode=Exclusive) is Success(false) else {
        return Success(0)
      }
      Failure(
        @Platform.PlatformError::bad_argument(
          module_name="Test",
          method_name="with_lock",
          description="boom",
        ),
      )
    })
    guard fail_res is Failure(BadArgument(..)) else { return Success(false) }
    guard h2.try_lock(mode=Exclusive) is Success(true) else {
      return Success(false)
    }
    guard h2.unlock() is Success(_) else { return Success(false) }
    Success(true)
  })
  assert_eq(lock_ok, @Concurrent.Outcome::Success(true))

  // Custom File::make without lock ops returns Unsupported
  let custom = @Platform.File::make({
    stat: () => {
      file_type: File,
      size: 0L,
      mtime: None,
      atime: None,
      birthtime: None,
      mode: None,
      uid: None,
      gid: None,
    },
    sync: () => (),
    read_at: (_, _) => b"",
    write_at: (_, _) => 0,
    append: _ => 0,
    truncate: _ => (),
    close: () => (),
  })
  assert_true(custom.try_lock() is Failure(SystemError(kind=Unsupported, ..)))
  assert_true(custom.lock() is Failure(SystemError(kind=Unsupported, ..)))
  assert_true(custom.unlock() is Failure(SystemError(kind=Unsupported, ..)))

  // ChildProcessSpawner::bytes with mock
  let spawner = @Platform.ChildProcessSpawner::mock(_cmd => {
    Success({ exit_code: 0, stdout: b"\x00\x01\x02\xFF", stderr: b"", pid: 7, })
  })
  assert_eq(
    spawner.bytes(@Platform.ChildProcess::make("mock-bin")),
    @Concurrent.Outcome::Success(b"\x00\x01\x02\xFF"),
  )
}
