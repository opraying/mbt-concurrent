///|
/// Shared behavioural suite for every `FileSystem` backend. The same functions run
/// against `FileSystem::memory()` on every target (this file) and against
/// `FileSystem::live()` on native (`fs_parity_live_test.mbt`), so any divergence
/// between the two backends shows up as a failure. `root` must be an existing, empty,
/// canonical (symlink-free) directory.
fn[A] fsp_ok(
  out : @Concurrent.Outcome[A, @Platform.PlatformError],
  what : String,
) -> A raise {
  match out {
    Success(v) => v
    other => fail("\{what}: expected Success, got \{other.map(_ => ())}")
  }
}

///|
fn[A] fsp_kind(
  out : @Concurrent.Outcome[A, @Platform.PlatformError],
  kind : @Platform.SystemErrorKind,
  what : String,
) -> Unit raise {
  match out {
    Failure(e) if e.kind() == Some(kind) => ()
    other => fail("\{what}: expected \{kind}, got \{other.map(_ => ())}")
  }
}

///|
fn[A] fsp_bad_argument(
  out : @Concurrent.Outcome[A, @Platform.PlatformError],
  what : String,
) -> Unit raise {
  match out {
    Failure(BadArgument(..)) => ()
    other => fail("\{what}: expected BadArgument, got \{other.map(_ => ())}")
  }
}

///|
fn[A] fsp_failed(
  out : @Concurrent.Outcome[A, @Platform.PlatformError],
  what : String,
) -> Unit raise {
  match out {
    Failure(_) => ()
    other => fail("\{what}: expected Failure, got \{other.map(_ => ())}")
  }
}

///|
async fn fsp_read(fs : @Platform.FileSystem, path : String) -> String {
  fsp_ok(fs.read_file_string(path), "read \{path}")
}

///|
async fn fsp_exists(fs : @Platform.FileSystem, path : String) -> Bool {
  fsp_ok(fs.exists(path), "exists \{path}")
}

///|
/// Run `f` with a fresh scope that is closed (sequentially) afterwards, even on failure.
async fn fsp_scoped(f : async (@Async.AsyncScope) -> Unit) -> Unit {
  let scope = @Async.AsyncScope::new()
  defer @async.protect_from_cancel(() => {
    ignore(scope.close_sequential(Succeeded, 3000))
  })
  f(scope)
}

///|
/// Whether permission bits are enforced for the current user (false when the live suite
/// runs as root, which bypasses `EACCES`).
async fn fsp_permissions_enforced(
  fs : @Platform.FileSystem,
  root : String,
) -> Bool {
  let probe = root + "/perm-probe.txt"
  fsp_ok(fs.write_file_string(probe, "p"), "write perm probe")
  fsp_ok(fs.chmod(probe, 0o000), "chmod perm probe")
  let enforced = fs.read_file(probe) is Failure(_)
  fsp_ok(fs.chmod(probe, 0o644), "restore perm probe")
  fsp_ok(fs.remove(probe), "remove perm probe")
  enforced
}

///|
/// Contents, open flags, truncation, UTF-8, unicode names, streams and sinks.
async fn fsp_suite_contents(fs : @Platform.FileSystem, root : String) -> Unit {
  let j = (name : String) => root + "/" + name
  let bin = j("a.bin")
  fsp_ok(fs.write_file(bin, b"\x00\x01\xfe\xff"[:]), "write binary")
  assert_eq(fsp_ok(fs.read_file(bin), "read binary"), b"\x00\x01\xfe\xff")
  assert_eq(fsp_ok(fs.stat(bin), "stat binary").size, 4L)
  assert_eq(fsp_ok(fs.stat(bin), "stat binary").file_type, File)
  // W truncates, A appends, RPlus overwrites in place without truncating
  fsp_ok(fs.write_file_string(bin, "xy"), "write W")
  assert_eq(fsp_read(fs, bin), "xy")
  fsp_ok(fs.append(bin, b"z"[:]), "append")
  assert_eq(fsp_read(fs, bin), "xyz")
  fsp_ok(fs.write_file_string(bin, "Q", flag=RPlus), "write RPlus")
  assert_eq(fsp_read(fs, bin), "Qyz")
  // Exclusive flags refuse an existing file and leave it untouched
  fsp_kind(
    fs.write_file_string(bin, "no", flag=WX),
    AlreadyExists,
    "WX existing",
  )
  fsp_kind(
    fs.write_file_string(bin, "no", flag=AX),
    AlreadyExists,
    "AX existing",
  )
  fsp_kind(
    fs.write_file_string(bin, "no", flag=WXPlus),
    AlreadyExists,
    "WX+ existing",
  )
  assert_eq(fsp_read(fs, bin), "Qyz")
  // Non-creating flag on a missing file
  fsp_kind(
    fs.write_file_string(j("missing.txt"), "x", flag=RPlus),
    NotFound,
    "RPlus missing",
  )
  assert_eq(fsp_exists(fs, j("missing.txt")), false)
  // Read-only flag is rejected before touching the file
  fsp_kind(fs.write_file_string(bin, "no", flag=R), PermissionDenied, "R write")
  assert_eq(fsp_read(fs, bin), "Qyz")
  // Empty file
  fsp_ok(fs.write_file(j("empty"), b""[:]), "write empty")
  assert_eq(fsp_ok(fs.stat(j("empty")), "stat empty").size, 0L)
  assert_eq(fsp_ok(fs.read_file(j("empty")), "read empty"), b"")
  // truncate shrinks, zero-fills when growing, defaults to 0, rejects negatives
  fsp_ok(fs.truncate(bin, length=1L), "truncate shrink")
  assert_eq(fsp_ok(fs.read_file(bin), "read shrunk"), b"Q")
  fsp_ok(fs.truncate(bin, length=4L), "truncate grow")
  assert_eq(fsp_ok(fs.read_file(bin), "read grown"), b"Q\x00\x00\x00")
  fsp_ok(fs.truncate(bin), "truncate default")
  assert_eq(fsp_ok(fs.stat(bin), "stat truncated").size, 0L)
  fsp_bad_argument(fs.truncate(bin, length=-1L), "truncate negative")
  fsp_kind(fs.truncate(j("nope"), length=1L), NotFound, "truncate missing")
  // Invalid UTF-8
  fsp_ok(fs.write_file(j("bad.txt"), b"ok\xff\xfe"[:]), "write invalid utf8")
  fsp_kind(fs.read_file_string(j("bad.txt")), InvalidData, "read invalid utf8")
  // Unicode file names and contents round-trip and list back unchanged
  let uni_name = "ünï-文件 ✓.txt"
  fsp_ok(fs.write_file_string(j(uni_name), "héllo 🌍"), "write unicode")
  assert_eq(fsp_read(fs, j(uni_name)), "héllo 🌍")
  assert_true(fsp_ok(fs.read_directory(root), "list root").contains(uni_name))
  // stream: chunking, offset and byte budget
  fsp_ok(fs.write_file_string(j("s.txt"), "0123456789"), "write stream src")
  let chunks = fsp_ok(
    fs
    .stream(j("s.txt"), chunk_size=3, offset=2L, bytes_to_read=5L)
    .run_collect(),
    "stream window",
  )
  assert_eq(chunks.length(), 2)
  let joined = StringBuilder()
  for c in chunks {
    joined.write_string(@utf8.decode_lossy(c[:]))
  }
  assert_eq(joined.to_string(), "23456")
  assert_eq(
    fsp_ok(fs.stream(j("s.txt"), offset=100L).run_collect(), "stream past end").length(),
    0,
  )
  fsp_kind(fs.stream(j("none.txt")).run_collect(), NotFound, "stream missing")
  fsp_bad_argument(
    fs.stream(j("s.txt"), chunk_size=0).run_collect(),
    "stream chunk 0",
  )
  // sink: truncate by default, append with flag A
  let parts : Array[Bytes] = [b"ab", b"cd"]
  fsp_ok(
    @Stream.Stream::from_view(parts[:]).run(fs.sink(j("sink.txt"))),
    "sink W",
  )
  fsp_ok(
    @Stream.Stream::from_view(parts[:]).run(fs.sink(j("sink.txt"), flag=A)),
    "sink A",
  )
  assert_eq(fsp_read(fs, j("sink.txt")), "abcdabcd")
  fsp_ok(
    @Stream.Stream::from_view(parts[:]).run(fs.sink(j("sink.txt"))),
    "sink W2",
  )
  assert_eq(fsp_read(fs, j("sink.txt")), "abcd")
  fsp_kind(
    @Stream.Stream::from_view(parts[:]).run(fs.sink(j("no/dir/sink.txt"))),
    NotFound,
    "sink into missing dir",
  )
}

///|
/// OS error mapping shared by both backends: ENOENT, EEXIST, EISDIR, ENOTDIR,
/// ENOTEMPTY and EACCES, and that a failed operation leaves the tree untouched.
async fn fsp_suite_errors(fs : @Platform.FileSystem, root : String) -> Unit {
  let j = (name : String) => root + "/" + name
  let f = j("f.txt")
  let d = j("d")
  let e = j("e")
  fsp_ok(fs.write_file_string(f, "data"), "write f")
  fsp_ok(fs.make_directory(d), "mkdir d")
  fsp_ok(fs.write_file_string(d + "/c.txt", "child"), "write d/c")
  fsp_ok(fs.make_directory(e), "mkdir e")
  // ENOENT -> NotFound
  let none = j("none")
  fsp_kind(fs.read_file(none), NotFound, "read_file missing")
  fsp_kind(fs.stat(none), NotFound, "stat missing")
  fsp_kind(fs.lstat(none), NotFound, "lstat missing")
  fsp_kind(fs.read_directory(none), NotFound, "read_directory missing")
  fsp_kind(fs.remove(none), NotFound, "remove missing")
  fsp_kind(fs.rename(none, j("x")), NotFound, "rename missing")
  fsp_kind(fs.copy_file(none, j("x")), NotFound, "copy_file missing")
  fsp_kind(fs.copy(none, j("x")), NotFound, "copy missing")
  fsp_kind(
    fs.write_file_string(none + "/x.txt", "x"),
    NotFound,
    "write into missing dir",
  )
  fsp_kind(fs.make_directory(none + "/x"), NotFound, "mkdir missing parent")
  fsp_kind(fs.real_path(none), NotFound, "real_path missing")
  fsp_kind(fs.chmod(none, 0o644), NotFound, "chmod missing")
  fsp_kind(fs.access(none), NotFound, "access missing")
  fsp_kind(fs.rename(f, none + "/f.txt"), NotFound, "rename into missing dir")
  fsp_kind(
    fs.make_temp_directory(directory=none),
    NotFound,
    "make_temp_directory missing",
  )
  fsp_ok(fs.remove(none, force=true), "remove missing force")
  fsp_ok(
    fs.remove(none, recursive=true, force=true),
    "remove missing force rec",
  )
  assert_eq(fsp_exists(fs, none), false)
  fsp_scoped(scope => {
    fsp_kind(fs.open(none, scope), NotFound, "open R missing")
    fsp_kind(fs.open(none, scope, flag=RPlus), NotFound, "open R+ missing")
  })
  // EEXIST -> AlreadyExists
  fsp_kind(fs.make_directory(d), AlreadyExists, "mkdir existing dir")
  fsp_kind(fs.make_directory(f), AlreadyExists, "mkdir over file")
  fsp_kind(
    fs.make_directory(f, recursive=true),
    AlreadyExists,
    "mkdir -p over file",
  )
  fsp_ok(fs.make_directory(d, recursive=true), "mkdir -p existing dir")
  fsp_kind(fs.symlink(f, d), AlreadyExists, "symlink onto dir")
  fsp_kind(fs.symlink(d, f), AlreadyExists, "symlink onto file")
  fsp_scoped(scope => {
    fsp_kind(fs.open(f, scope, flag=WX), AlreadyExists, "open WX existing")
    fsp_kind(fs.open(f, scope, flag=AXPlus), AlreadyExists, "open AX+ existing")
  })
  // EISDIR -> BadResource
  fsp_kind(fs.read_file(d), BadResource, "read_file dir")
  fsp_kind(fs.write_file_string(d, "x"), BadResource, "write_file dir")
  fsp_kind(fs.append(d, b"x"[:]), BadResource, "append dir")
  fsp_kind(fs.copy_file(f, d), BadResource, "copy_file onto dir")
  fsp_kind(fs.rename(f, e), BadResource, "rename file onto dir")
  // Creating "name/" fails: EISDIR on Linux, ENOENT on macOS.
  match fs.write_file_string(j("new-dir/"), "x") {
    Failure(err) if err.kind() is Some(BadResource | NotFound) => ()
    other => fail("create with trailing slash: \{other}")
  }
  assert_eq(fsp_exists(fs, j("new-dir")), false)
  fsp_scoped(scope => {
    fsp_kind(fs.open(d, scope, flag=W), BadResource, "open dir W")
  })
  // ENOTDIR -> BadResource
  fsp_kind(fs.stat(f + "/x"), BadResource, "stat through file")
  fsp_kind(fs.stat(f + "/"), BadResource, "stat file with trailing slash")
  fsp_kind(fs.read_directory(f), BadResource, "read_directory file")
  fsp_kind(
    fs.write_file_string(f + "/x", "x"),
    BadResource,
    "write through file",
  )
  fsp_kind(fs.make_directory(f + "/x"), BadResource, "mkdir through file")
  fsp_kind(
    fs.make_directory(f + "/x/y", recursive=true),
    BadResource,
    "mkdir -p through file",
  )
  fsp_kind(fs.rename(e, f), BadResource, "rename dir onto file")
  fsp_kind(fs.remove(f + "/"), BadResource, "remove file with trailing slash")
  // Effect `exists` only maps NotFound to false; ENOTDIR stays an error
  fsp_kind(fs.access(f + "/x"), BadResource, "access through file")
  fsp_kind(fs.exists(f + "/x"), BadResource, "exists through file")
  // ENOTEMPTY -> DirectoryNotEmpty (Linux may report EEXIST for rename onto a non-empty dir)
  fsp_kind(fs.remove(d), DirectoryNotEmpty, "remove non-empty dir")
  match fs.rename(e, d) {
    Failure(err) if err.kind() is Some(DirectoryNotEmpty | AlreadyExists) => ()
    other => fail("rename onto non-empty dir: \{other}")
  }
  // EINVAL: moving a directory into itself fails
  fsp_failed(fs.rename(d, d + "/inner"), "rename dir into itself")
  // Every failure above left the tree untouched
  assert_eq(fsp_read(fs, f), "data")
  assert_eq(fsp_read(fs, d + "/c.txt"), "child")
  assert_eq(fsp_ok(fs.stat(e), "stat e").file_type, Directory)
  assert_eq(fsp_exists(fs, d + "/inner"), false)
  assert_eq(fsp_ok(fs.read_directory(d), "list d"), ["c.txt"])
  assert_eq(fsp_ok(fs.read_directory(e), "list e"), [])
  // EACCES -> PermissionDenied (skipped when the live suite runs as root)
  if fsp_permissions_enforced(fs, root) {
    let locked = j("locked.txt")
    fsp_ok(fs.write_file_string(locked, "secret"), "write locked")
    fsp_ok(fs.chmod(locked, 0o200), "chmod write-only")
    fsp_kind(fs.read_file(locked), PermissionDenied, "read write-only file")
    fsp_kind(
      fs.access(locked, readable=true),
      PermissionDenied,
      "access readable",
    )
    fsp_ok(fs.access(locked, writable=true), "access writable")
    fsp_ok(fs.chmod(locked, 0o400), "chmod read-only")
    fsp_kind(
      fs.write_file_string(locked, "x"),
      PermissionDenied,
      "write read-only file",
    )
    fsp_kind(
      fs.access(locked, writable=true),
      PermissionDenied,
      "access writable",
    )
    assert_eq(fsp_read(fs, locked), "secret")
    fsp_ok(fs.chmod(e, 0o500), "chmod dir read-only")
    fsp_kind(
      fs.write_file_string(e + "/x", "x"),
      PermissionDenied,
      "create in read-only dir",
    )
    fsp_kind(
      fs.make_directory(e + "/x"),
      PermissionDenied,
      "mkdir in read-only dir",
    )
    fsp_ok(fs.chmod(e, 0o755), "restore dir mode")
    fsp_ok(fs.chmod(d, 0o300), "chmod dir unreadable")
    fsp_kind(fs.read_directory(d), PermissionDenied, "list unreadable dir")
    fsp_ok(fs.chmod(d, 0o755), "restore unreadable dir")
    fsp_ok(fs.chmod(locked, 0o644), "restore locked")
  }
}

///|
/// Symbolic links: stat vs lstat, write-through, real_path, links to directories,
/// dangling links, loops and `no_follow`. `read_link` only runs when `has_read_link`.
async fn fsp_suite_symlinks(
  fs : @Platform.FileSystem,
  root : String,
  has_read_link~ : Bool,
) -> Unit {
  let j = (name : String) => root + "/" + name
  let t = j("t.txt")
  let l = j("l.txt")
  fsp_ok(fs.write_file_string(t, "target"), "write target")
  fsp_ok(fs.symlink(t, l), "symlink absolute")
  fsp_ok(fs.symlink("t.txt", j("rel.txt")), "symlink relative")
  assert_eq(fsp_ok(fs.stat(l), "stat link").file_type, File)
  assert_eq(fsp_ok(fs.stat(l), "stat link").size, 6L)
  assert_eq(fsp_ok(fs.lstat(l), "lstat link").file_type, SymbolicLink)
  assert_eq(fsp_read(fs, l), "target")
  assert_eq(fsp_read(fs, j("rel.txt")), "target")
  assert_eq(fsp_ok(fs.real_path(l), "real_path link"), t)
  assert_eq(fsp_ok(fs.real_path(j("rel.txt")), "real_path rel"), t)
  // Writing through the link updates the target
  fsp_ok(fs.write_file_string(l, "updated"), "write through link")
  assert_eq(fsp_read(fs, t), "updated")
  if has_read_link {
    assert_eq(fsp_ok(fs.read_link(l), "read_link"), t)
    assert_eq(fsp_ok(fs.read_link(j("rel.txt")), "read_link rel"), "t.txt")
    fsp_kind(fs.read_link(t), BadResource, "read_link regular file")
  }
  // Directory listings report the link itself
  let entries = fsp_ok(fs.read_directory_entries(root), "entries")
  assert_true(entries.contains({ name: "l.txt", file_type: SymbolicLink, }))
  assert_true(entries.contains({ name: "t.txt", file_type: File, }))
  // A link to a directory can be traversed for every operation
  let dd = j("dd")
  let ld = j("ld")
  fsp_ok(fs.make_directory(dd), "mkdir dd")
  fsp_ok(fs.symlink(dd, ld), "symlink dir")
  assert_eq(fsp_ok(fs.stat(ld), "stat dir link").file_type, Directory)
  fsp_ok(fs.make_directory(ld + "/sub"), "mkdir through dir link")
  fsp_ok(
    fs.make_directory(ld + "/deep/er", recursive=true),
    "mkdir -p through dir link",
  )
  fsp_ok(fs.write_file_string(ld + "/sub/x.txt", "x"), "write through dir link")
  assert_eq(fsp_read(fs, dd + "/sub/x.txt"), "x")
  fsp_ok(fs.rename(j("rel.txt"), ld + "/moved.txt"), "rename into dir link")
  assert_eq(
    fsp_ok(fs.lstat(dd + "/moved.txt"), "lstat moved").file_type,
    SymbolicLink,
  )
  fsp_ok(fs.symlink(t, ld + "/inner-link"), "symlink inside dir link")
  assert_eq(
    fsp_ok(fs.lstat(dd + "/inner-link"), "lstat inner").file_type,
    SymbolicLink,
  )
  assert_eq(fsp_ok(fs.read_directory(ld), "list dir link"), [
    "deep", "inner-link", "moved.txt", "sub",
  ])
  assert_eq(
    fsp_ok(fs.real_path(ld + "/sub"), "real_path through dir link"),
    dd + "/sub",
  )
  // Removing a link never touches its target
  fsp_ok(fs.remove(l), "remove file link")
  assert_eq(fsp_read(fs, t), "updated")
  fsp_ok(fs.remove(ld), "remove dir link")
  assert_eq(fsp_exists(fs, dd + "/sub/x.txt"), true)
  // Dangling links
  fsp_ok(fs.symlink(j("ghost"), j("dangling")), "symlink dangling")
  assert_eq(fsp_exists(fs, j("dangling")), false)
  assert_eq(
    fsp_ok(fs.lstat(j("dangling")), "lstat dangling").file_type,
    SymbolicLink,
  )
  fsp_kind(fs.stat(j("dangling")), NotFound, "stat dangling")
  fsp_kind(fs.read_file(j("dangling")), NotFound, "read dangling")
  fsp_ok(fs.remove(j("dangling")), "remove dangling")
  // Loops
  fsp_ok(fs.symlink(j("loop-b"), j("loop-a")), "symlink loop a")
  fsp_ok(fs.symlink(j("loop-a"), j("loop-b")), "symlink loop b")
  fsp_kind(fs.stat(j("loop-a")), BadResource, "stat loop")
  fsp_kind(fs.read_file(j("loop-a")), BadResource, "read loop")
  // no_follow refuses a final symlink but opens regular files
  fsp_ok(fs.symlink(t, l), "recreate link")
  fsp_scoped(scope => {
    fsp_kind(
      fs.open(l, scope, no_follow=true),
      BadResource,
      "open no_follow link",
    )
    let h = fsp_ok(fs.open(t, scope, no_follow=true), "open no_follow file")
    assert_eq(fsp_ok(h.read_alloc(7), "read no_follow"), Some(b"updated"))
  })
}

///|
/// `File` handles: cursor, positioned IO, append mode, permissions per open flag,
/// handle truncation and advisory locks.
async fn fsp_suite_handles(fs : @Platform.FileSystem, root : String) -> Unit {
  let j = (name : String) => root + "/" + name
  let path = j("h.txt")
  fsp_scoped(scope => {
    let h = fsp_ok(fs.open(path, scope, flag=WPlus), "open w+")
    fsp_ok(h.write_all(b"hello world"[:]), "write_all")
    assert_eq(fsp_ok(h.seek(0L, Start), "seek 0"), 0L)
    assert_eq(fsp_ok(h.read_alloc(5), "read 5"), Some(b"hello"))
    assert_eq(fsp_ok(h.read_alloc(5, position=6L), "pread"), Some(b"world"))
    // positional read leaves the cursor alone
    assert_eq(fsp_ok(h.read_alloc(1), "read after pread"), Some(b" "))
    assert_eq(fsp_ok(h.seek(-1L, Current), "seek back"), 5L)
    assert_eq(fsp_ok(h.read_alloc(100), "read rest"), Some(b" world"))
    assert_eq(fsp_ok(h.read_alloc(10), "read at eof"), None)
    let buf = FixedArray::make(4, b'\x00')
    assert_eq(fsp_ok(h.read(buf, position=0L), "read into buffer"), 4)
    assert_eq(Bytes::from_array(buf[:]), b"hell")
    assert_eq(fsp_ok(h.stat(), "handle stat").size, 11L)
    fsp_ok(h.truncate(length=5L), "handle truncate")
    assert_eq(fsp_ok(h.stat(), "stat after truncate").size, 5L)
    // the cursor was beyond the new end and moves back to it
    assert_eq(fsp_ok(h.seek(0L, Current), "cursor after truncate"), 5L)
    fsp_ok(h.write_all(b"!"[:]), "write at clamped cursor")
    fsp_ok(h.sync(), "sync")
  })
  assert_eq(fsp_read(fs, path), "hello!")
  fsp_scoped(scope => {
    // read-only handle refuses writes and truncation
    let r = fsp_ok(fs.open(path, scope), "open r")
    fsp_kind(r.write(b"x"[:]), PermissionDenied, "write on R handle")
    fsp_kind(r.truncate(), PermissionDenied, "truncate on R handle")
    assert_eq(fsp_ok(r.read_alloc(6), "read on R"), Some(b"hello!"))
    // write-only handle refuses reads
    let w = fsp_ok(fs.open(j("w.txt"), scope, flag=W), "open w")
    fsp_kind(w.read_alloc(1), PermissionDenied, "read on W handle")
    fsp_ok(w.write_all(b"abc"[:]), "write on W")
    // append handle always writes at the end, whatever the cursor
    let a = fsp_ok(fs.open(path, scope, flag=APlus), "open a+")
    ignore(a.seek(0L, Start))
    fsp_ok(a.write_all(b"?"[:]), "append write")
    assert_eq(
      fsp_ok(a.read_alloc(100, position=0L), "read a+"),
      Some(b"hello!?"),
    )
  })
  assert_eq(fsp_read(fs, path), "hello!?")
  assert_eq(fsp_read(fs, j("w.txt")), "abc")
  // Advisory locks conflict across two handles on the same file
  fsp_scoped(scope => {
    let h1 = fsp_ok(fs.open(path, scope, flag=RPlus), "open lock 1")
    let h2 = fsp_ok(fs.open(path, scope, flag=RPlus), "open lock 2")
    assert_eq(fsp_ok(h1.try_lock(), "h1 exclusive"), true)
    assert_eq(fsp_ok(h2.try_lock(mode=Shared), "h2 shared blocked"), false)
    fsp_ok(h1.unlock(), "h1 unlock")
    assert_eq(fsp_ok(h1.try_lock(mode=Shared), "h1 shared"), true)
    assert_eq(fsp_ok(h2.try_lock(mode=Shared), "h2 shared"), true)
    assert_eq(fsp_ok(h2.try_lock(mode=Exclusive), "h2 upgrade blocked"), false)
    fsp_ok(h1.unlock(), "h1 unlock shared")
    fsp_ok(h2.unlock(), "h2 unlock shared")
    let out = h1.with_lock(() => {
      guard h2.try_lock() is Success(false) else { return Success(0) }
      Success(42)
    })
    assert_eq(fsp_ok(out, "with_lock"), 42)
    assert_eq(fsp_ok(h2.try_lock(), "released after with_lock"), true)
    fsp_ok(h2.unlock(), "h2 unlock")
  })
}

///|
/// Tree operations: recursive copy, copy guards, rename replacement rules, removal,
/// directory listings, and temporary files and directories.
async fn fsp_suite_tree(fs : @Platform.FileSystem, root : String) -> Unit {
  let j = (name : String) => root + "/" + name
  let src = j("src")
  fsp_ok(
    fs.make_directory(src + "/sub/deeper", recursive=true),
    "mkdir -p tree",
  )
  fsp_ok(
    fs.make_directory(src + "/sub/deeper", recursive=true),
    "mkdir -p again",
  )
  fsp_ok(fs.write_file_string(src + "/a.txt", "A"), "write a")
  fsp_ok(fs.write_file_string(src + "/sub/b.txt", "B"), "write b")
  assert_eq(fsp_ok(fs.read_directory(src, recursive=true), "list recursive"), [
    "a.txt", "sub", "sub/b.txt", "sub/deeper",
  ])
  assert_eq(fsp_ok(fs.read_directory(src), "list flat"), ["a.txt", "sub"])
  // Recursive copy
  let dst = j("dst")
  fsp_ok(fs.copy(src, dst), "copy tree")
  assert_eq(fsp_ok(fs.read_directory(dst, recursive=true), "list copy"), [
    "a.txt", "sub", "sub/b.txt", "sub/deeper",
  ])
  assert_eq(fsp_read(fs, dst + "/sub/b.txt"), "B")
  fsp_kind(
    fs.copy(src + "/a.txt", dst + "/a.txt"),
    AlreadyExists,
    "copy no overwrite",
  )
  fsp_ok(fs.write_file_string(src + "/a.txt", "A2"), "update a")
  fsp_ok(
    fs.copy(src + "/a.txt", dst + "/a.txt", overwrite=true),
    "copy overwrite",
  )
  assert_eq(fsp_read(fs, dst + "/a.txt"), "A2")
  // Copying a directory into itself fails instead of recursing forever
  fsp_bad_argument(fs.copy(src, src + "/sub/inner"), "copy into own subdir")
  fsp_bad_argument(fs.copy(src, src), "copy onto itself")
  assert_eq(fsp_exists(fs, src + "/sub/inner"), false)
  // copy_file onto itself keeps the content; from a directory leaves nothing behind
  fsp_ok(fs.copy_file(src + "/a.txt", src + "/a.txt"), "copy_file self")
  assert_eq(fsp_read(fs, src + "/a.txt"), "A2")
  fsp_kind(fs.copy_file(src, j("from-dir")), BadResource, "copy_file from dir")
  assert_eq(fsp_exists(fs, j("from-dir")), false)
  // copy_file overwrites an existing file in place
  fsp_ok(
    fs.copy_file(src + "/sub/b.txt", dst + "/a.txt"),
    "copy_file overwrite",
  )
  assert_eq(fsp_read(fs, dst + "/a.txt"), "B")
  // rename: replaces a file, replaces an empty directory, moves whole trees
  fsp_ok(fs.write_file_string(j("r1.txt"), "one"), "write r1")
  fsp_ok(fs.write_file_string(j("r2.txt"), "two"), "write r2")
  fsp_ok(fs.rename(j("r1.txt"), j("r2.txt")), "rename replace file")
  assert_eq(fsp_read(fs, j("r2.txt")), "one")
  assert_eq(fsp_exists(fs, j("r1.txt")), false)
  fsp_ok(fs.rename(j("r2.txt"), j("r2.txt")), "rename onto itself")
  assert_eq(fsp_read(fs, j("r2.txt")), "one")
  fsp_ok(fs.make_directory(j("empty-target")), "mkdir empty target")
  fsp_ok(fs.rename(dst, j("empty-target")), "rename dir onto empty dir")
  assert_eq(fsp_read(fs, j("empty-target") + "/sub/b.txt"), "B")
  assert_eq(fsp_exists(fs, dst), false)
  fsp_ok(fs.rename(j("empty-target"), j("moved")), "rename tree")
  assert_eq(
    fsp_ok(fs.read_directory(j("moved"), recursive=true), "list moved"),
    ["a.txt", "sub", "sub/b.txt", "sub/deeper"],
  )
  // remove: empty directory without recursive, trees with recursive
  fsp_ok(fs.remove(j("moved") + "/sub/deeper"), "remove empty dir")
  fsp_ok(fs.remove(j("moved"), recursive=true), "remove tree")
  assert_eq(fsp_exists(fs, j("moved")), false)
  // Temporary directories and files
  let t1 = fsp_ok(
    fs.make_temp_directory(directory=root, prefix="tmpd"),
    "temp dir 1",
  )
  let t2 = fsp_ok(
    fs.make_temp_directory(directory=root, prefix="tmpd"),
    "temp dir 2",
  )
  assert_true(t1 != t2)
  assert_true(t1.has_prefix(root + "/tmpd"))
  assert_eq(fsp_ok(fs.stat(t1), "stat temp dir").file_type, Directory)
  assert_eq(fsp_ok(fs.read_directory(t1), "list temp dir"), [])
  let tf = fsp_ok(
    fs.make_temp_file(directory=root, prefix="tmpf", suffix=".json"),
    "temp file",
  )
  assert_true(tf.has_suffix(".json"))
  assert_eq(fsp_ok(fs.read_file(tf), "read temp file"), b"")
  let scoped_dir = Ref("")
  let scoped_file = Ref("")
  fsp_scoped(scope => {
    scoped_dir.val = fsp_ok(
      fs.make_temp_directory_scoped(scope, directory=root),
      "scoped temp dir",
    )
    scoped_file.val = fsp_ok(
      fs.make_temp_file_scoped(scope, directory=root),
      "scoped temp file",
    )
    fsp_ok(
      fs.write_file_string(scoped_dir.val + "/x", "x"),
      "write in scoped dir",
    )
  })
  assert_eq(fsp_exists(fs, scoped_dir.val), false)
  assert_eq(fsp_exists(fs, scoped_file.val), false)
}

///|
/// Run every shared suite against `fs`, each inside its own fresh subdirectory of `root`.
async fn fsp_run_all(
  fs : @Platform.FileSystem,
  root : String,
  has_read_link~ : Bool,
) -> Unit {
  let sub = (name : String) => {
    let dir = root + "/" + name
    fsp_ok(fs.make_directory(dir), "mkdir suite dir \{name}")
    dir
  }
  fsp_suite_contents(fs, sub("contents"))
  fsp_suite_errors(fs, sub("errors"))
  fsp_suite_symlinks(fs, sub("symlinks"), has_read_link~)
  fsp_suite_handles(fs, sub("handles"))
  fsp_suite_tree(fs, sub("tree"))
}

///|
async test "FileSystem parity suite: memory backend" {
  let fs = @Platform.FileSystem::memory()
  let root = fsp_ok(fs.make_temp_directory(prefix="fsp"), "temp root")
  fsp_run_all(fs, root, has_read_link=true)
  fsp_ok(fs.remove(root, recursive=true), "cleanup")
  assert_eq(fsp_exists(fs, root), false)
}
