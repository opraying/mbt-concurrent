/// - **Overlay**: raii-async — Effect-v4 `FileSystem` service: scoped file handles, derived operations, and `Stream` / `Sink` bridges over a pluggable `FileSystemImpl`.

///|
/// Kind of a file-system entry (Effect `File.Type`).
#derive(Eq, @debug.Debug)
pub(all) enum FileType {
  File
  Directory
  SymbolicLink
  BlockDevice
  CharacterDevice
  FIFO
  Socket
  Unknown
}

///|
/// Metadata of a file-system entry (Effect `File.Info`). Times are milliseconds since
/// the Unix epoch; fields a backend cannot report are `None` (the live backend reports
/// `file_type`, `size`, `mtime`, `atime`, and `birthtime`).
#derive(Eq, @debug.Debug)
pub(all) struct FileInfo {
  file_type : FileType
  size : Int64
  mtime : Int64?
  atime : Int64?
  birthtime : Int64?
  mode : Int32?
  uid : Int32?
  gid : Int32?
}

///|
/// One entry of a directory listing (Effect `DirectoryEntry`).
#derive(Eq, @debug.Debug)
pub(all) struct DirectoryEntry {
  name : String
  file_type : FileType
}

///|
/// How a file is opened (Effect `OpenFlag`): `R` = `"r"` read existing, `RPlus` = `"r+"`
/// read/write existing, `W` = `"w"` create or truncate for writing, `WX` = `"wx"` like
/// `W` but fail if the path exists, `WPlus` / `WXPlus` = the read/write variants, `A` =
/// `"a"` create or append, `AX` = `"ax"` exclusive append, `APlus` / `AXPlus` = read/append.
#derive(Eq, @debug.Debug)
pub(all) enum OpenFlag {
  R
  RPlus
  W
  WX
  WPlus
  WXPlus
  A
  AX
  APlus
  AXPlus
}

///|
/// Parse Effect's string form of an open flag (`"r"`, `"r+"`, `"w"`, `"wx"`, `"w+"`, `"wx+"`,
/// `"a"`, `"ax"`, `"a+"`, `"ax+"`); any other text gives `None`.
pub fn OpenFlag::parse(text : StringView) -> OpenFlag? {
  match text {
    "r" => Some(R)
    "r+" => Some(RPlus)
    "w" => Some(W)
    "wx" => Some(WX)
    "w+" => Some(WPlus)
    "wx+" => Some(WXPlus)
    "a" => Some(A)
    "ax" => Some(AX)
    "a+" => Some(APlus)
    "ax+" => Some(AXPlus)
    _ => None
  }
}

///|
/// Effect's string form of this open flag (the inverse of `OpenFlag::parse`).
pub fn OpenFlag::as_str(self : OpenFlag) -> String {
  match self {
    R => "r"
    RPlus => "r+"
    W => "w"
    WX => "wx"
    WPlus => "w+"
    WXPlus => "wx+"
    A => "a"
    AX => "ax"
    APlus => "a+"
    AXPlus => "ax+"
  }
}

///|
fn OpenFlag::can_read(self : OpenFlag) -> Bool {
  self is (R | RPlus | WPlus | WXPlus | APlus | AXPlus)
}

///|
fn OpenFlag::can_write(self : OpenFlag) -> Bool {
  !(self is R)
}

///|
fn OpenFlag::is_append(self : OpenFlag) -> Bool {
  self is (A | AX | APlus | AXPlus)
}

///|
fn OpenFlag::is_exclusive(self : OpenFlag) -> Bool {
  self is (WX | WXPlus | AX | AXPlus)
}

///|
fn OpenFlag::truncates(self : OpenFlag) -> Bool {
  self is (W | WX | WPlus | WXPlus)
}

///|
fn OpenFlag::creates(self : OpenFlag) -> Bool {
  !(self is (R | RPlus))
}

///|
/// Origin of a `File::seek` offset (Effect `SeekMode`).
#derive(Eq, @debug.Debug)
pub(all) enum SeekMode {
  Start
  Current
}

///|
/// A change reported by `FileSystem::watch` (Effect `WatchEvent`); the payload is the
/// affected path, prefixed with the watched path.
#derive(Eq, @debug.Debug)
pub(all) enum WatchEvent {
  Create(String)
  Update(String)
  Remove(String)
}

///|
/// Advisory file-lock mode for `File::lock`, `File::try_lock`, and `File::with_lock`.
#derive(Eq, @debug.Debug)
pub(all) enum FileLockMode {
  Shared
  Exclusive
}

///|
pub impl Show for FileLockMode with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend FileLockMode with Show::{output, to_string}

///|
/// Optional advisory file-locking primitives attached to a `File` via `File::with_lock_ops`.
pub(all) struct FileLockOps {
  lock : async (FileLockMode) -> Unit
  try_lock : async (FileLockMode) -> Bool
  unlock : async () -> Unit
}

///|
/// Positioned IO primitives behind a `File` handle. Every function may raise; `File` maps
/// raised errors to `PlatformError`. `read_at(position, size)` returns at most `size`
/// bytes and an empty result at end of file; `write_at` / `append` return the number of
/// bytes written.
pub(all) struct FileBackend {
  stat : async () -> FileInfo
  sync : async () -> Unit
  read_at : async (Int64, Int32) -> Bytes
  write_at : async (Int64, Bytes) -> Int32
  append : async (Bytes) -> Int32
  truncate : async (Int64) -> Unit
  close : async () -> Unit
}

///|
/// An open file (Effect `File`) with a private cursor. Obtained from `FileSystem::open`,
/// which closes it when its scope closes; reads and writes advance the cursor unless an
/// explicit `position` is given, and append-mode handles always write at the end.
pub struct File {
  priv backend : FileBackend
  priv lock_ops : FileLockOps?
  priv path : String
  priv append : Bool
  priv mut position : Int64
}

///|
/// Wrap positioned IO primitives into a `File` handle; `append` makes every write go to
/// the end of the file, `path` is only used in error messages. For custom
/// `FileSystemImpl::open` implementations.
pub fn File::make(
  backend : FileBackend,
  path~ : String = "",
  append~ : Bool = false,
) -> File {
  { backend, lock_ops: None, path, append, position: 0L, }
}

///|
/// Attach advisory file-locking primitives (`FileLockOps`) to a `File` handle.
pub fn File::with_lock_ops(self : File, ops : FileLockOps) -> File {
  { ..self, lock_ops: Some(ops), }
}

///|
async fn[A] File::call(
  self : File,
  method_name : String,
  f : async () -> A,
) -> @Concurrent.Outcome[A, PlatformError] noraise {
  pf_run("FileSystem", method_name, Some(self.path), () => Success(f()))
}

///|
/// Metadata of the open file.
pub async fn File::stat(
  self : File,
) -> @Concurrent.Outcome[FileInfo, PlatformError] noraise {
  self.call("File.stat", () => (self.backend.stat)())
}

///|
/// Flush the file's data and metadata to stable storage.
pub async fn File::sync(
  self : File,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  self.call("File.sync", () => (self.backend.sync)())
}

///|
/// Move the cursor to `offset` (from `Start`) or by `offset` (from `Current`) and return
/// the new position. Rejects seeks before position `0` with `BadArgument` without
/// modifying the cursor.
pub fn File::seek(
  self : File,
  offset : Int64,
  from : SeekMode,
) -> @Concurrent.Outcome[Int64, PlatformError] {
  let next = match from {
    Start => offset
    Current => self.position + offset
  }
  if next < 0L {
    return Failure(
      PlatformError::bad_argument(
        module_name="FileSystem",
        method_name="File.seek",
        description="seek position must not be negative",
      ),
    )
  }
  self.position = next
  Success(self.position)
}

///|
/// Read up to `size` bytes into a fresh buffer (Effect `readAlloc`). Returns `None` at
/// end of file. Without `position` the read starts at the cursor and advances it; with
/// `position` the cursor is left untouched.
pub async fn File::read_alloc(
  self : File,
  size : Int32,
  position? : Int64,
) -> @Concurrent.Outcome[Bytes?, PlatformError] noraise {
  if size < 0 {
    return Failure(
      PlatformError::bad_argument(
        module_name="FileSystem",
        method_name="File.read_alloc",
        description="size must not be negative",
      ),
    )
  }
  if position is Some(pos) && pos < 0L {
    return Failure(
      PlatformError::bad_argument(
        module_name="FileSystem",
        method_name="File.read_alloc",
        description="position must not be negative",
      ),
    )
  }
  self.call("File.read_alloc", () => {
    let at = position.unwrap_or(self.position)
    let bytes = (self.backend.read_at)(at, size)
    if position is None {
      self.position = at + bytes.length().to_int64()
    }
    if bytes.is_empty() {
      None
    } else {
      Some(bytes)
    }
  })
}

///|
/// Read into `buffer` and return the number of bytes read (`0` at end of file); cursor
/// handling is the same as `read_alloc`.
pub async fn File::read(
  self : File,
  buffer : FixedArray[Byte],
  position? : Int64,
) -> @Concurrent.Outcome[Int32, PlatformError] noraise {
  if position is Some(pos) && pos < 0L {
    return Failure(
      PlatformError::bad_argument(
        module_name="FileSystem",
        method_name="File.read",
        description="position must not be negative",
      ),
    )
  }
  match self.read_alloc(buffer.length(), position?) {
    Success(Some(bytes)) => {
      buffer.blit_from_bytes(0, bytes, 0, bytes.length())
      Success(bytes.length())
    }
    Success(None) => Success(0)
    other => other.map(_ => 0)
  }
}

///|
/// Write `data` at the cursor (or at the end for append handles), advance the cursor and
/// return how many bytes were written, which may be fewer than `data.length()`.
pub async fn File::write(
  self : File,
  data : BytesView,
) -> @Concurrent.Outcome[Int32, PlatformError] noraise {
  self.call("File.write", () => {
    let owned = data.to_owned()
    if self.append {
      (self.backend.append)(owned)
    } else {
      let n = (self.backend.write_at)(self.position, owned)
      self.position = self.position + n.to_int64()
      n
    }
  })
}

///|
/// Write all of `data`, retrying short writes; fails with `WriteZero` if the backend
/// stops accepting bytes.
pub async fn File::write_all(
  self : File,
  data : BytesView,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  let mut rest = data
  while !rest.is_empty() {
    match self.write(rest) {
      Success(n) =>
        if n <= 0 {
          return Failure(
            PlatformError::system_error(
              WriteZero,
              module_name="FileSystem",
              method_name="File.write_all",
              description="write returned 0 bytes written",
              path_or_descriptor=self.path,
            ),
          )
        } else {
          rest = rest[n:]
        }
      other => return other.map(_ => ())
    }
  }
  Success(())
}

///|
/// Resize the file to `length` bytes (default `0`), zero-filling when it grows; a cursor
/// beyond the new end moves back to it.
pub async fn File::truncate(
  self : File,
  length~ : Int64 = 0L,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  if length < 0L {
    return Failure(
      PlatformError::bad_argument(
        module_name="FileSystem",
        method_name="File.truncate",
        description="length must not be negative",
      ),
    )
  }
  self.call("File.truncate", () => {
    (self.backend.truncate)(length)
    if !self.append && self.position > length {
      self.position = length
    }
  })
}

///|
/// Acquire an advisory lock on this file in `mode` (default `Exclusive`), suspending
/// until the lock can be acquired. Fails with `Unsupported` if the backend does not
/// provide advisory locking.
pub async fn File::lock(
  self : File,
  mode~ : FileLockMode = Exclusive,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  match self.lock_ops {
    Some(ops) => self.call("File.lock", () => (ops.lock)(mode))
    None =>
      Failure(
        PlatformError::unsupported(
          module_name="FileSystem",
          method_name="File.lock",
          description="advisory file locking is not supported by this file backend",
          path_or_descriptor=self.path,
        ),
      )
  }
}

///|
/// Attempt to acquire an advisory lock on this file in `mode` (default `Exclusive`)
/// without blocking; returns `true` if acquired or `false` if a conflicting lock is held.
/// Fails with `Unsupported` if the backend does not provide advisory locking.
pub async fn File::try_lock(
  self : File,
  mode~ : FileLockMode = Exclusive,
) -> @Concurrent.Outcome[Bool, PlatformError] noraise {
  match self.lock_ops {
    Some(ops) => self.call("File.try_lock", () => (ops.try_lock)(mode))
    None =>
      Failure(
        PlatformError::unsupported(
          module_name="FileSystem",
          method_name="File.try_lock",
          description="advisory file locking is not supported by this file backend",
          path_or_descriptor=self.path,
        ),
      )
  }
}

///|
/// Release any advisory lock held by this file handle. Fails with `Unsupported` if the
/// backend does not provide advisory locking.
pub async fn File::unlock(
  self : File,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  match self.lock_ops {
    Some(ops) => self.call("File.unlock", () => (ops.unlock)())
    None =>
      Failure(
        PlatformError::unsupported(
          module_name="FileSystem",
          method_name="File.unlock",
          description="advisory file locking is not supported by this file backend",
          path_or_descriptor=self.path,
        ),
      )
  }
}

///|
/// Acquire an advisory lock on this file in `mode` (default `Exclusive`), run `f`, and
/// always release the lock before returning (even if `f` fails, raises, or is cancelled).
pub async fn[A] File::with_lock(
  self : File,
  mode~ : FileLockMode = Exclusive,
  f : async () -> @Concurrent.Outcome[A, PlatformError],
) -> @Concurrent.Outcome[A, PlatformError] noraise {
  match self.lock(mode~) {
    Success(_) => ()
    Failure(err) => return Failure(err)
    FailureWithCleanup(err, c) => return FailureWithCleanup(err, c)
    Interrupted(r) => return Interrupted(r)
    InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
    Defect(d) => return Defect(d)
  }
  defer (@async.protect_from_cancel(() => ignore(self.unlock())) catch {
    _ => ()
  })
  pf_run("FileSystem", "File.with_lock", Some(self.path), f)
}

///|
/// The primitive operations a file-system backend provides (the argument of Effect's
/// `FileSystem.make`). Every function may raise: `FileSystem` maps raised errors to
/// `PlatformError` and cancellation to `Interrupted`. Argument order follows the public
/// methods: `access(path, readable, writable)`, `make_directory(path, recursive, mode)`,
/// `make_temp_directory(directory, prefix)`, `open(path, flag, mode)`,
/// `remove(path, recursive, force)`, `symlink(target, link_path)`,
/// `utimes(path, atime_ms, mtime_ms)`, `watch(path, recursive)`,
/// `write_file(path, data, flag, mode)`.
pub(all) struct FileSystemImpl {
  access : async (String, Bool, Bool) -> Unit
  chmod : async (String, Int32) -> Unit
  chown : async (String, Int32, Int32) -> Unit
  copy_file : async (String, String) -> Unit
  link : async (String, String) -> Unit
  lstat : async (String) -> FileInfo
  make_directory : async (String, Bool, Int32?) -> Unit
  make_temp_directory : async (String?, String) -> String
  open : async (String, OpenFlag, Int32?) -> File
  read_directory_entries : async (String) -> Array[DirectoryEntry]
  read_file : async (String) -> Bytes
  read_link : async (String) -> String
  real_path : async (String) -> String
  remove : async (String, Bool, Bool) -> Unit
  rename : async (String, String) -> Unit
  stat : async (String) -> FileInfo
  symlink : async (String, String) -> Unit
  truncate : async (String, Int64) -> Unit
  utimes : async (String, Int64, Int64) -> Unit
  watch : (String, Bool) -> @Stream.Stream[WatchEvent, PlatformError]
  write_file : async (String, Bytes, OpenFlag, Int32?) -> Unit
}

///|
/// File-system service (Effect `FileSystem`). Every operation is cancellation-safe and
/// returns `@Concurrent.Outcome[_, PlatformError]`. Obtain one with `FileSystem::live()`
/// (real IO on native and wasm), `FileSystem::memory()` (in-memory, for tests),
/// `FileSystem::make_noop()` or `FileSystem::make(impl)`.
pub struct FileSystem {
  priv ops : FileSystemImpl
  // True for `FileSystem::make_noop()`: the derived operations then fail like
  // Effect's `makeNoop` (named after themselves) instead of deriving from `ops`.
  priv noop : Bool
}

///|
/// Build a `FileSystem` from backend primitives (Effect `FileSystem.make`); `exists`,
/// `copy`, the string and temp-file helpers, `stream` and `sink` are derived from them.
pub fn FileSystem::make(ops : FileSystemImpl) -> FileSystem {
  { ops, noop: false, }
}

///|
fn fs_not_found(method_name : String, path : String) -> PlatformError {
  PlatformError::system_error(
    NotFound,
    module_name="FileSystem",
    method_name~,
    description="No such file or directory",
    path_or_descriptor=path,
  )
}

///|
/// The primitives of the no-op file system (Effect `makeNoop` defaults): lookups fail
/// with `NotFound`, `remove` succeeds, and creating operations fail with `Unsupported`.
/// Override individual fields with struct update syntax to stub a file system in tests.
pub fn FileSystem::noop_impl() -> FileSystemImpl {
  let unsupported = (method_name : String, path : String) => {
    PlatformError::unsupported(
      module_name="FileSystem",
      method_name~,
      description="not implemented by the no-op file system",
      path_or_descriptor=path,
    )
  }
  {
    access: (path, _, _) => raise fs_not_found("access", path),
    chmod: (path, _) => raise fs_not_found("chmod", path),
    chown: (path, _, _) => raise fs_not_found("chown", path),
    copy_file: (path, _) => raise fs_not_found("copyFile", path),
    link: (path, _) => raise fs_not_found("link", path),
    lstat: path => raise fs_not_found("lstat", path),
    make_directory: (path, _, _) => raise unsupported("make_directory", path),
    make_temp_directory: (_, prefix) => {
      raise unsupported("make_temp_directory", prefix)
    },
    open: (path, _, _) => raise fs_not_found("open", path),
    read_directory_entries: path => {
      raise fs_not_found("readDirectoryEntries", path)
    },
    read_file: path => raise fs_not_found("readFile", path),
    read_link: path => raise fs_not_found("readLink", path),
    real_path: path => raise fs_not_found("realPath", path),
    remove: (_, _, _) => (),
    rename: (path, _) => raise fs_not_found("rename", path),
    stat: path => raise fs_not_found("stat", path),
    symlink: (path, _) => raise fs_not_found("symlink", path),
    truncate: (path, _) => raise fs_not_found("truncate", path),
    utimes: (path, _, _) => raise fs_not_found("utimes", path),
    watch: (path, _) => @Stream.Stream::fail(fs_not_found("watch", path)),
    write_file: (path, _, _, _) => raise fs_not_found("writeFile", path),
  }
}

///|
/// A file system on which nothing exists (Effect `FileSystem.makeNoop`): every
/// operation fails with `NotFound` named after itself (`readFileString`, `copy`, ...),
/// `exists` is `false`, `remove` succeeds, and `make_directory` and the temp-file
/// operations die with "not implemented". `FileSystem::noop_impl` gives the primitives
/// for building a stub with some operations overridden.
pub fn FileSystem::make_noop() -> FileSystem {
  { ops: FileSystem::noop_impl(), noop: true, }
}

///|
/// Effect `makeNoop` dies with "not implemented" for the creating operations.
fn fs_noop_die() -> @Concurrent.Defect {
  { message: "not implemented", location: "FileSystem.makeNoop", }
}

///|
async fn[A] FileSystem::call(
  _self : FileSystem,
  method_name : String,
  path : String,
  f : async () -> A,
) -> @Concurrent.Outcome[A, PlatformError] noraise {
  pf_run("FileSystem", method_name, Some(path), () => Success(f()))
}

///|
/// Check that `path` exists and, when requested, is readable and / or writable; fails
/// with `NotFound` or `PermissionDenied`.
pub async fn FileSystem::access(
  self : FileSystem,
  path : String,
  readable~ : Bool = false,
  writable~ : Bool = false,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  self.call("access", path, () => (self.ops.access)(path, readable, writable))
}

///|
/// Whether `path` exists: `access` with `NotFound` turned into `false`.
pub async fn FileSystem::exists(
  self : FileSystem,
  path : String,
) -> @Concurrent.Outcome[Bool, PlatformError] noraise {
  match self.access(path) {
    Success(_) => Success(true)
    Failure(e) if e.is_not_found() => Success(false)
    other => other.map(_ => false)
  }
}

///|
/// Change the permission bits of `path` to `mode`.
pub async fn FileSystem::chmod(
  self : FileSystem,
  path : String,
  mode : Int32,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  self.call("chmod", path, () => (self.ops.chmod)(path, mode))
}

///|
/// Change the owner and group of `path`.
pub async fn FileSystem::chown(
  self : FileSystem,
  path : String,
  uid : Int32,
  gid : Int32,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  self.call("chown", path, () => (self.ops.chown)(path, uid, gid))
}

///|
/// Copy the regular file `from_path` to `to_path`, replacing an existing file.
pub async fn FileSystem::copy_file(
  self : FileSystem,
  from_path : String,
  to_path : String,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  self.call("copy_file", from_path, () => {
    (self.ops.copy_file)(from_path, to_path)
  })
}

///|
/// Order names by UTF-16 code units (`ls` in the C locale). `String::compare` orders by
/// length first, which would list `"sub"` before `"a.txt"`.
fn fs_compare_names(a : String, b : String) -> Int32 {
  let n = if a.length() < b.length() { a.length() } else { b.length() }
  for i = 0; i < n; i = i + 1 {
    let ca = a.code_unit_at(i)
    let cb = b.code_unit_at(i)
    if ca != cb {
      return if ca < cb { -1 } else { 1 }
    }
  }
  a.length().compare(b.length())
}

///|
fn fs_join(dir : String, name : String) -> String {
  if dir.has_suffix("/") {
    dir + name
  } else {
    dir + "/" + name
  }
}

///|
/// Whether `to_path` is `from_path` itself or lies inside it, compared both lexically
/// and through `real_path` (so a symbolic link into the source is caught too). Copying a
/// directory there would recurse forever.
async fn fs_copy_target_inside_source(
  fs : FileSystem,
  from_path : String,
  to_path : String,
) -> Bool noraise {
  let p = Path::posix()
  let inside = (src : String, dst : String) => {
    src == dst || src == "/" || dst.has_prefix(src + "/")
  }
  if inside(p.resolve([from_path][:]), p.resolve([to_path][:])) {
    return true
  }
  guard fs.real_path(from_path) is Success(real_from) else { return false }
  let real_to = match fs.real_path(to_path) {
    Success(r) => r
    _ =>
      match fs.real_path(p.dirname(to_path)) {
        Success(parent) => fs_join(parent, p.basename(to_path))
        _ => return false
      }
  }
  inside(real_from, real_to)
}

///|
/// Copy a file or a whole directory tree from `from_path` to `to_path`. When `overwrite`
/// is `false` (default), copying onto an existing destination fails with `AlreadyExists`;
/// `preserve_timestamps` re-applies the source access and modification times (and fails
/// on backends without `utimes`). Symbolic links are followed. Copying a directory into
/// itself or one of its descendants fails with `BadArgument` (Node `ERR_FS_CP_EINVAL`).
pub async fn FileSystem::copy(
  self : FileSystem,
  from_path : String,
  to_path : String,
  overwrite~ : Bool = false,
  preserve_timestamps~ : Bool = false,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  if self.noop {
    return Failure(fs_not_found("copy", from_path))
  }
  let info = match self.stat(from_path) {
    Success(i) => i
    other => return other.map(_ => ())
  }
  if info.file_type is Directory {
    if fs_copy_target_inside_source(self, from_path, to_path) {
      return Failure(
        PlatformError::bad_argument(
          module_name="FileSystem",
          method_name="copy",
          description="cannot copy directory \{from_path} into itself (\{to_path})",
        ),
      )
    }
    match self.make_directory(to_path, recursive=true) {
      Success(_) => ()
      other => return other
    }
    let entries = match self.read_directory_entries(from_path) {
      Success(es) => es
      other => return other.map(_ => ())
    }
    for entry in entries {
      match
        self.copy(
          fs_join(from_path, entry.name),
          fs_join(to_path, entry.name),
          overwrite~,
          preserve_timestamps~,
        ) {
        Success(_) => ()
        other => return other
      }
    }
  } else {
    if !overwrite {
      match self.exists(to_path) {
        Success(false) => ()
        Success(true) =>
          return Failure(
            PlatformError::system_error(
              AlreadyExists,
              module_name="FileSystem",
              method_name="copy",
              description="destination already exists",
              path_or_descriptor=from_path,
            ),
          )
        other => return other.map(_ => ())
      }
    }
    match self.copy_file(from_path, to_path) {
      Success(_) => ()
      other => return other
    }
  }
  if preserve_timestamps &&
    info.atime is Some(atime) &&
    info.mtime is Some(mtime) {
    return self.utimes(to_path, atime, mtime)
  }
  Success(())
}

///|
/// Create the hard link `to_path` referring to the existing file `from_path`.
pub async fn FileSystem::link(
  self : FileSystem,
  from_path : String,
  to_path : String,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  self.call("link", from_path, () => (self.ops.link)(from_path, to_path))
}

///|
/// Create the symbolic link `to_path` whose target is `from_path` (Effect's argument order).
pub async fn FileSystem::symlink(
  self : FileSystem,
  from_path : String,
  to_path : String,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  self.call("symlink", from_path, () => (self.ops.symlink)(from_path, to_path))
}

///|
/// The target stored in the symbolic link at `path`.
pub async fn FileSystem::read_link(
  self : FileSystem,
  path : String,
) -> @Concurrent.Outcome[String, PlatformError] noraise {
  self.call("read_link", path, () => (self.ops.read_link)(path))
}

///|
/// The canonical absolute path of `path` with every symbolic link resolved.
pub async fn FileSystem::real_path(
  self : FileSystem,
  path : String,
) -> @Concurrent.Outcome[String, PlatformError] noraise {
  self.call("real_path", path, () => (self.ops.real_path)(path))
}

///|
/// Metadata of `path`, following symbolic links.
pub async fn FileSystem::stat(
  self : FileSystem,
  path : String,
) -> @Concurrent.Outcome[FileInfo, PlatformError] noraise {
  self.call("stat", path, () => (self.ops.stat)(path))
}

///|
/// Metadata of `path` itself, without following a final symbolic link.
pub async fn FileSystem::lstat(
  self : FileSystem,
  path : String,
) -> @Concurrent.Outcome[FileInfo, PlatformError] noraise {
  self.call("lstat", path, () => (self.ops.lstat)(path))
}

///|
/// Create the directory `path`. With `recursive` missing parents are created and an
/// existing directory is not an error; `mode` sets the permission bits where supported.
pub async fn FileSystem::make_directory(
  self : FileSystem,
  path : String,
  recursive~ : Bool = false,
  mode? : Int32,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  if self.noop {
    return Defect(fs_noop_die())
  }
  self.call("make_directory", path, () => {
    (self.ops.make_directory)(path, recursive, mode)
  })
}

///|
/// Create a fresh, uniquely named directory and return its path: inside `directory` when
/// given, otherwise in the system temporary location. The name starts with `prefix`.
pub async fn FileSystem::make_temp_directory(
  self : FileSystem,
  directory? : String,
  prefix~ : String = "tmp",
) -> @Concurrent.Outcome[String, PlatformError] noraise {
  if self.noop {
    return Defect(fs_noop_die())
  }
  self.call("make_temp_directory", directory.unwrap_or(prefix), () => {
    (self.ops.make_temp_directory)(directory, prefix)
  })
}

///|
fn fs_release_error(
  out : @Concurrent.Outcome[Unit, PlatformError],
) -> Result[Unit, String] {
  match out {
    Success(_) => Ok(())
    Failure(e) | FailureWithCleanup(e, _) => Err(e.message())
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      Err("interrupted while releasing")
    Defect(d) => Err(d.message)
  }
}

///|
/// Like `make_temp_directory`, but the directory and everything in it is removed when
/// `scope` closes (Effect `makeTempDirectoryScoped`).
pub async fn FileSystem::make_temp_directory_scoped(
  self : FileSystem,
  scope : @Async.AsyncScope,
  directory? : String,
  prefix~ : String = "tmp",
) -> @Concurrent.Outcome[String, PlatformError] noraise {
  scope.acquire_release(
    "FileSystem.make_temp_directory",
    () => self.make_temp_directory(directory?, prefix~),
    (path, _exit) => {
      fs_release_error(self.remove(path, recursive=true, force=true))
    },
  )
}

///|
let fs_unique_counter : Ref[Int32] = { val: 0, }

///|
/// A name fragment that is unique within this process and unlikely to collide across
/// processes (wall-clock milliseconds plus a counter, in hex). Not cryptographically secure.
fn fs_unique_name() -> String {
  fs_unique_counter.val += 1
  let now = @env.now()
  "\{now.to_string(radix=16)}\{fs_unique_counter.val.to_string(radix=16)}"
}

///|
/// Create an empty, uniquely named file and return its path. The file lives in its own
/// fresh temporary directory (created like `make_temp_directory`), and its name ends
/// with `suffix`.
pub async fn FileSystem::make_temp_file(
  self : FileSystem,
  directory? : String,
  prefix~ : String = "tmp",
  suffix~ : String = "",
) -> @Concurrent.Outcome[String, PlatformError] noraise {
  if self.noop {
    return Defect(fs_noop_die())
  }
  let dir = match self.make_temp_directory(directory?, prefix~) {
    Success(d) => d
    other => return other
  }
  let path = fs_join(dir, fs_unique_name() + suffix)
  match self.write_file(path, b"", flag=WX) {
    Success(_) => Success(path)
    other => {
      ignore(self.remove(dir, recursive=true, force=true))
      other.map(_ => path)
    }
  }
}

///|
/// Like `make_temp_file`, but the file and its temporary directory are removed when
/// `scope` closes (Effect `makeTempFileScoped`).
pub async fn FileSystem::make_temp_file_scoped(
  self : FileSystem,
  scope : @Async.AsyncScope,
  directory? : String,
  prefix~ : String = "tmp",
  suffix~ : String = "",
) -> @Concurrent.Outcome[String, PlatformError] noraise {
  scope.acquire_release(
    "FileSystem.make_temp_file",
    () => self.make_temp_file(directory?, prefix~, suffix~),
    (path, _exit) => {
      let dir = Path::posix().dirname(path)
      fs_release_error(self.remove(dir, recursive=true, force=true))
    },
  )
}

///|
/// Open `path` and return a `File` handle that is closed when `scope` closes. `flag`
/// (default `R`) selects read / write / append / create behaviour, `mode` the permission
/// bits of a newly created file, and `no_follow` refuses to open a symbolic link at the
/// final path component (failing with `BadResource`).
pub async fn FileSystem::open(
  self : FileSystem,
  path : String,
  scope : @Async.AsyncScope,
  flag~ : OpenFlag = R,
  mode? : Int32,
  no_follow~ : Bool = false,
) -> @Concurrent.Outcome[File, PlatformError] noraise {
  if no_follow {
    match self.lstat(path) {
      Success(info) =>
        if info.file_type is SymbolicLink {
          return Failure(
            PlatformError::system_error(
              BadResource,
              module_name="FileSystem",
              method_name="open",
              description="cannot open symbolic link with no_follow",
              path_or_descriptor=path,
            ),
          )
        }
      Failure(err) if err.is_not_found() => ()
      Failure(err) => return Failure(err)
      FailureWithCleanup(err, c) => return FailureWithCleanup(err, c)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, c) => return InterruptedWithCleanup(r, c)
      Defect(d) => return Defect(d)
    }
  }
  scope.acquire_release(
    "FileSystem.open",
    () => self.call("open", path, () => (self.ops.open)(path, flag, mode)),
    (file, _exit) => {
      (file.backend.close)() catch {
        err => return Err("closing \{path} failed: \{@debug.to_string(err)}")
      }
      Ok(())
    },
  )
}

///|
/// The typed entries of the directory `path`, without `.` and `..`. The built-in
/// backends return them sorted by name in code-unit order.
pub async fn FileSystem::read_directory_entries(
  self : FileSystem,
  path : String,
) -> @Concurrent.Outcome[Array[DirectoryEntry], PlatformError] noraise {
  self.call("read_directory_entries", path, () => {
    (self.ops.read_directory_entries)(path)
  })
}

///|
/// The names in the directory `path`. With `recursive` the result contains every
/// descendant as a path relative to `path`, sorted in code-unit order so a directory
/// comes before its contents. Symbolic links to directories are listed but not entered.
pub async fn FileSystem::read_directory(
  self : FileSystem,
  path : String,
  recursive~ : Bool = false,
) -> @Concurrent.Outcome[Array[String], PlatformError] noraise {
  if self.noop {
    return Failure(fs_not_found("readDirectory", path))
  }
  let out : Array[String] = []
  let pending : Array[(String, String)] = [(path, "")]
  while pending.pop() is Some((dir, rel)) {
    let entries = match self.read_directory_entries(dir) {
      Success(es) => es
      other => return other.map(_ => out)
    }
    let subdirs : Array[(String, String)] = []
    for entry in entries {
      let rel_name = if rel.is_empty() {
        entry.name
      } else {
        rel + "/" + entry.name
      }
      out.push(rel_name)
      if recursive && entry.file_type is Directory {
        subdirs.push((fs_join(dir, entry.name), rel_name))
      }
    }
    while subdirs.pop() is Some(sub) {
      pending.push(sub)
    }
  }
  if recursive {
    out.sort_by(fs_compare_names)
  }
  Success(out)
}

///|
/// Read the whole file at `path`.
pub async fn FileSystem::read_file(
  self : FileSystem,
  path : String,
) -> @Concurrent.Outcome[Bytes, PlatformError] noraise {
  self.call("read_file", path, () => (self.ops.read_file)(path))
}

///|
/// Read the whole file at `path` as UTF-8 text; bytes that are not valid UTF-8 fail with
/// a `SystemError` of kind `InvalidData`.
pub async fn FileSystem::read_file_string(
  self : FileSystem,
  path : String,
) -> @Concurrent.Outcome[String, PlatformError] noraise {
  if self.noop {
    return Failure(fs_not_found("readFileString", path))
  }
  match self.read_file(path) {
    Success(bytes) =>
      Success(@utf8.decode(bytes)) catch {
        _ =>
          Failure(
            PlatformError::system_error(
              InvalidData,
              module_name="FileSystem",
              method_name="read_file_string",
              description="file is not valid UTF-8",
              path_or_descriptor=path,
            ),
          )
      }
    other => other.map(_ => "")
  }
}

///|
/// Remove the file, link or empty directory at `path`. `recursive` also removes a
/// directory's contents; `force` makes a missing path succeed.
pub async fn FileSystem::remove(
  self : FileSystem,
  path : String,
  recursive~ : Bool = false,
  force~ : Bool = false,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  self.call("remove", path, () => (self.ops.remove)(path, recursive, force))
}

///|
/// Move `old_path` to `new_path`, atomically replacing an existing file.
pub async fn FileSystem::rename(
  self : FileSystem,
  old_path : String,
  new_path : String,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  self.call("rename", old_path, () => (self.ops.rename)(old_path, new_path))
}

///|
/// Resize the file at `path` to `length` bytes (default `0`), zero-filling when it grows.
pub async fn FileSystem::truncate(
  self : FileSystem,
  path : String,
  length~ : Int64 = 0L,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  if length < 0L {
    return Failure(
      PlatformError::bad_argument(
        module_name="FileSystem",
        method_name="truncate",
        description="length must not be negative",
      ),
    )
  }
  self.call("truncate", path, () => (self.ops.truncate)(path, length))
}

///|
/// Set the access and modification times of `path`, in milliseconds since the Unix epoch.
pub async fn FileSystem::utimes(
  self : FileSystem,
  path : String,
  atime : Int64,
  mtime : Int64,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  self.call("utimes", path, () => (self.ops.utimes)(path, atime, mtime))
}

///|
/// Write `data` to `path`. `flag` (default `W`: create or truncate) may be `A` to append
/// or `WX` / `AX` to fail when the file already exists; `mode` sets the permission bits
/// of a newly created file.
pub async fn FileSystem::write_file(
  self : FileSystem,
  path : String,
  data : BytesView,
  flag~ : OpenFlag = W,
  mode? : Int32,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  if !flag.can_write() {
    return Failure(
      PlatformError::system_error(
        PermissionDenied,
        module_name="FileSystem",
        method_name="write_file",
        description="flag \{flag.as_str()} does not allow writing",
        path_or_descriptor=path,
      ),
    )
  }
  self.call("write_file", path, () => {
    (self.ops.write_file)(path, data.to_owned(), flag, mode)
  })
}

///|
/// Write `data` to `path` encoded as UTF-8; options as in `write_file`.
pub async fn FileSystem::write_file_string(
  self : FileSystem,
  path : String,
  data : StringView,
  flag~ : OpenFlag = W,
  mode? : Int32,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  if self.noop {
    return Failure(fs_not_found("writeFileString", path))
  }
  self.write_file(path, @utf8.encode(data), flag~, mode?)
}

///|
/// Append `data` to `path`, creating the file if needed (`write_file` with flag `A`).
pub async fn FileSystem::append(
  self : FileSystem,
  path : String,
  data : BytesView,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  self.write_file(path, data, flag=A)
}

///|
/// Stream the contents of `path` as byte chunks of at most `chunk_size` bytes (default
/// 64 KiB), starting at byte `offset` and stopping after `bytes_to_read` bytes when
/// given. The file is opened when the stream starts and closed when its scope closes.
pub fn FileSystem::stream(
  self : FileSystem,
  path : String,
  chunk_size~ : Int32 = 65536,
  offset~ : Int64 = 0L,
  bytes_to_read? : Int64,
) -> @Stream.Stream[Bytes, PlatformError] {
  if chunk_size <= 0 || offset < 0L || (bytes_to_read is Some(b) && b < 0L) {
    return @Stream.Stream::fail(
      PlatformError::bad_argument(
        module_name="FileSystem",
        method_name="stream",
        description="chunk_size must be positive and offset/bytes_to_read must not be negative",
      ),
    )
  }
  @Stream.Stream::from_pull((scope, _group) => {
    match self.open(path, scope, flag=R) {
      Success(file) => {
        ignore(file.seek(offset, Start))
        let mut total = 0L
        let mut done = false
        @Stream.Pull::new(() => {
          if done {
            return End
          }
          let want = match bytes_to_read {
            Some(limit) => {
              let left = limit - total
              if left <= 0L {
                done = true
                return End
              }
              if left < chunk_size.to_int64() {
                left.to_int()
              } else {
                chunk_size
              }
            }
            None => chunk_size
          }
          match file.read_alloc(want) {
            Success(Some(bytes)) => {
              total += bytes.length().to_int64()
              Emit([bytes])
            }
            Success(None) => {
              done = true
              End
            }
            other => {
              done = true
              Halt(other.to_cause())
            }
          }
        })
      }
      other => @Stream.Pull::halt(other.to_cause())
    }
  })
}

///|
/// A sink that writes every incoming chunk to `path`. The file is opened with `flag`
/// (default `W`: create or truncate) when the sink starts and closed when its scope closes.
pub fn FileSystem::sink(
  self : FileSystem,
  path : String,
  flag~ : OpenFlag = W,
  mode? : Int32,
) -> @Stream.Sink[Unit, Bytes, PlatformError] {
  @Stream.Sink::new((pull, scope) => {
    let file = match self.open(path, scope, flag~, mode?) {
      Success(f) => f
      other => return other.map(_ => ())
    }
    while true {
      match pull.next() {
        Emit(chunk) =>
          for bytes in chunk {
            match file.write_all(bytes) {
              Success(_) => ()
              other => return other
            }
          }
        End => break
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
    Success(())
  })
}

///|
/// Tie a watcher's `release` to `scope`. When the scope is already closed the
/// finalizer cannot be registered: the watcher is released at once and the error to
/// halt the watch stream with is returned (`None` when the finalizer is registered).
fn fs_watch_bind_to_scope(
  scope : @Async.AsyncScope,
  path : String,
  release : () -> Unit,
) -> PlatformError? {
  match
    scope.add_finalizer("FileSystem.watch", _ => {
      release()
      Ok(())
    }) {
    Ok(_) => None
    Err(msg) => {
      release()
      Some(
        PlatformError::system_error(
          BadResource,
          module_name="FileSystem",
          method_name="watch",
          description=msg,
          path_or_descriptor=path,
        ),
      )
    }
  }
}

///|
/// Watch `path` for changes and emit a `WatchEvent` for every created, updated or removed
/// entry; `recursive` includes the whole subtree. The watcher is released when the
/// stream's scope closes. Fails with `Unsupported` where the backend cannot watch.
pub fn FileSystem::watch(
  self : FileSystem,
  path : String,
  recursive~ : Bool = false,
) -> @Stream.Stream[WatchEvent, PlatformError] {
  (self.ops.watch)(path, recursive)
}

///|
let fs_service_tag : @Layer.ServiceTag[FileSystem] = @Layer.ServiceTag::new(
  "Platform.FileSystem",
)

///|
/// The `@Layer.ServiceTag` under which a `FileSystem` is registered in a `@Layer.Context`.
pub fn FileSystem::tag() -> @Layer.ServiceTag[FileSystem] {
  fs_service_tag
}

///|
/// A layer providing this file system under `FileSystem::tag()`; use
/// `FileSystem::live().layer()`, `FileSystem::memory().layer()` or
/// `FileSystem::layer_noop()` (Effect `layerNoop`).
pub fn[E] FileSystem::layer(self : FileSystem) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(fs_service_tag, self)
}

///|
/// A layer providing `FileSystem::make_noop()` under `FileSystem::tag()` (Effect
/// `FileSystem.layerNoop`).
pub fn[E] FileSystem::layer_noop() -> @Layer.Layer[E] {
  FileSystem::make_noop().layer()
}
