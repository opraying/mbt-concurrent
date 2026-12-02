/// - **Overlay**: raii-async — Live `FileSystem` backend wrapping `moonbitlang/core/async/fs` on `native` and `wasm`.

///|
fn live_file_kind(kind : @fs.FileKind) -> FileType {
  match kind {
    Regular => File
    Directory => Directory
    SymLink => SymbolicLink
    BlockDevice => BlockDevice
    CharDevice => CharacterDevice
    Pipe => FIFO
    Socket => Socket
    _ => Unknown
  }
}

///|
fn live_open_mode(flag : OpenFlag) -> @fs.Mode {
  if flag.can_read() && flag.can_write() {
    ReadWrite
  } else if flag.can_write() {
    WriteOnly
  } else {
    ReadOnly
  }
}

///|
fn live_create_mode(flag : OpenFlag) -> @fs.CreateMode {
  if flag.is_exclusive() {
    CreateNew
  } else if flag.truncates() {
    CreateOrTruncate
  } else if flag.creates() {
    OpenOrCreate
  } else {
    OpenExisting
  }
}

///|
fn live_lock_mode(mode : FileLockMode) -> @fs.Lock {
  match mode {
    Shared => Shared
    Exclusive => Exclusive
  }
}

///|
async fn live_stat_impl(path : String, follow_symlink : Bool) -> FileInfo {
  let kind = @fs.kind(path, follow_symlink~)
  let file_type = live_file_kind(kind)
  let size = if kind is Regular {
    let size_path = if follow_symlink {
      @fs.realpath(path) catch {
        _ => path
      }
    } else {
      path
    }
    @fs.file_size(size_path)
  } else {
    0L
  }
  let mtime : Int64? = Some(@fs.mtime(path, follow_symlink~).msec()) catch {
    _ => None
  }
  let atime : Int64? = Some(@fs.atime(path, follow_symlink~).msec()) catch {
    _ => None
  }
  let birthtime : Int64? = Some(@fs.ctime(path, follow_symlink~).msec()) catch {
    _ => None
  }
  {
    file_type,
    size,
    mtime,
    atime,
    birthtime,
    mode: None,
    uid: None,
    gid: None,
  }
}

///|
async fn live_truncate_path(path : String, length : Int64) -> Unit {
  if length < 0L {
    raise PlatformError::bad_argument(
      module_name="FileSystem",
      method_name="truncate",
      description="length must not be negative",
    )
  }
  if length > 0x7fffffffL {
    raise PlatformError::bad_argument(
      module_name="FileSystem",
      method_name="truncate",
      description="length exceeds the supported truncate size (2 GiB)",
    )
  }
  let existing = @fs.read_binary(path)
  let target = length.to_int()
  let out : Array[Byte] = Array(capacity=target)
  let copy_len = if existing.length() < target {
    existing.length()
  } else {
    target
  }
  for i = 0; i < copy_len; i = i + 1 {
    out.push(existing[i])
  }
  while out.length() < target {
    out.push(b'\x00')
  }
  @fs.write_binary(
    path,
    Bytes::from_array(out)[:],
    create_mode=CreateOrTruncate,
  )
}

///|
fn live_fs_event_to_watch(ev : @fs.FsEvent) -> Array[WatchEvent] {
  match ev {
    Create(p) => [Create(p)]
    Modify(p) => [Update(p)]
    Remove(p) => [Remove(p)]
    Rename(old~, new~) => [Remove(old), Create(new)]
  }
}

///|
/// The live operating-system `FileSystem` backed by `moonbitlang/core/async/fs` on
/// `native` and `wasm` (on `js`, every operation fails with `PlatformError` `Unsupported`).
pub fn FileSystem::live() -> FileSystem {
  FileSystem::make({
    access: (path, readable, writable) => {
      // `@fs.kind` (unlike `@fs.exists`) reports why a path is unreachable, so
      // `access("file/child")` fails with ENOTDIR (`BadResource`) as in Effect.
      ignore(@fs.kind(path, follow_symlink=true))
      if readable && !@fs.can_read(path) {
        raise PlatformError::system_error(
          PermissionDenied,
          module_name="FileSystem",
          method_name="access",
          description="path is not readable",
          path_or_descriptor=path,
        )
      }
      if writable && !@fs.can_write(path) {
        raise PlatformError::system_error(
          PermissionDenied,
          module_name="FileSystem",
          method_name="access",
          description="path is not writable",
          path_or_descriptor=path,
        )
      }
    },
    chmod: (path, mode) => @fs.chmod(path, mode),
    chown: (path, _uid, _gid) => {
      raise PlatformError::unsupported(
        module_name="FileSystem",
        method_name="chown",
        description="chown is not exposed by moonbitlang/core/async/fs",
        path_or_descriptor=path,
      )
    },
    copy_file: (from_path, to_path) => {
      // Check the source before creating the destination so a failed copy leaves no
      // empty file behind, and treat copying a file onto itself as a no-op (libuv
      // `copyfile`): opening the destination with O_TRUNC would otherwise empty it.
      guard @fs.kind(from_path, follow_symlink=true) is Regular else {
        raise PlatformError::system_error(
          BadResource,
          module_name="FileSystem",
          method_name="copy_file",
          description="source is not a regular file",
          path_or_descriptor=from_path,
        )
      }
      if @fs.exists(to_path) {
        let same = (@fs.realpath(from_path) == @fs.realpath(to_path)) catch {
          _ => false
        }
        if same {
          return
        }
      }
      let src = @fs.open(from_path, mode=ReadOnly, create_mode=OpenExisting)
      defer src.close()
      let dst = @fs.open(to_path, mode=WriteOnly, create_mode=CreateOrTruncate)
      defer dst.close()
      dst.write_reader(src)
    },
    link: (from_path, _to_path) => {
      raise PlatformError::unsupported(
        module_name="FileSystem",
        method_name="link",
        description="hard link is not exposed by moonbitlang/core/async/fs",
        path_or_descriptor=from_path,
      )
    },
    lstat: path => live_stat_impl(path, false),
    make_directory: (path, recursive, mode) => {
      @fs.mkdir(path, permission?=mode, recursive~, allow_existing=recursive)
    },
    make_temp_directory: (directory, prefix) => {
      match directory {
        Some(dir) => {
          let target = fs_join(dir, "\{prefix}-\{fs_unique_name()}")
          @fs.mkdir(target, recursive=false, allow_existing=false)
          target
        }
        None => @fs.tmpdir(prefix~)
      }
    },
    open: (path, flag, mode) => {
      let handle = @fs.open(
        path,
        mode=live_open_mode(flag),
        append=flag.is_append(),
        create_mode=live_create_mode(flag),
        permission?=mode,
      )
      File::make(
        {
          stat: () => {
            let file_type = live_file_kind(handle.kind())
            let size = handle.size()
            let mtime : Int64? = Some(handle.mtime().msec()) catch { _ => None }
            let atime : Int64? = Some(handle.atime().msec()) catch { _ => None }
            let birthtime : Int64? = Some(handle.ctime().msec()) catch {
              _ => None
            }
            {
              file_type,
              size,
              mtime,
              atime,
              birthtime,
              mode: None,
              uid: None,
              gid: None,
            }
          },
          sync: () => handle.sync(),
          read_at: (pos, len) => {
            if pos < 0L {
              raise PlatformError::bad_argument(
                module_name="FileSystem",
                method_name="File.read_at",
                description="position must not be negative",
              )
            }
            if !flag.can_read() {
              raise PlatformError::system_error(
                PermissionDenied,
                module_name="FileSystem",
                method_name="File.read",
                description="file was not opened for reading",
                path_or_descriptor=path,
              )
            }
            if len <= 0 {
              return b""
            }
            let buf = FixedArray::make(len, b'\x00')
            let n = handle.at(pos).read_into(buf.mut_view()) catch {
                @io.ReaderError::UnexpectedEof => 0
                err => raise err
              }
            if n <= 0 {
              b""
            } else {
              let out : Array[Byte] = Array(capacity=n)
              for i = 0; i < n; i = i + 1 {
                out.push(buf[i])
              }
              Bytes::from_array(out)
            }
          },
          write_at: (pos, bytes) => {
            if pos < 0L {
              raise PlatformError::bad_argument(
                module_name="FileSystem",
                method_name="File.write_at",
                description="position must not be negative",
              )
            }
            if !flag.can_write() {
              raise PlatformError::system_error(
                PermissionDenied,
                module_name="FileSystem",
                method_name="File.write",
                description="file was not opened for writing",
                path_or_descriptor=path,
              )
            }
            handle.at(pos).write(bytes[:])
            bytes.length()
          },
          append: bytes => {
            if !flag.can_write() {
              raise PlatformError::system_error(
                PermissionDenied,
                module_name="FileSystem",
                method_name="File.write",
                description="file was not opened for writing",
                path_or_descriptor=path,
              )
            }
            handle.write(bytes[:])
            bytes.length()
          },
          truncate: length => {
            if !flag.can_write() {
              raise PlatformError::system_error(
                PermissionDenied,
                module_name="FileSystem",
                method_name="File.truncate",
                description="file was not opened for writing",
                path_or_descriptor=path,
              )
            }
            live_truncate_path(path, length)
          },
          close: () => handle.close(),
        },
        path~,
        append=flag.is_append(),
      ).with_lock_ops({
        lock: mode => handle.lock(live_lock_mode(mode)),
        try_lock: mode => handle.try_lock(live_lock_mode(mode)),
        unlock: () => handle.unlock(),
      })
    },
    read_directory_entries: path => {
      let dir = @fs.opendir(path)
      defer dir.close()
      let out : Array[DirectoryEntry] = []
      while dir.next(include_hidden=true, include_special=false) is Some(entry) {
        let entry_path = fs_join(path, entry.name)
        let ft = live_file_kind(@fs.kind(entry_path, follow_symlink=false)) catch {
          _ => if entry.is_dir { Directory } else { File }
        }
        out.push({ name: entry.name, file_type: ft, })
      }
      out.sort_by((a, b) => fs_compare_names(a.name, b.name))
      out
    },
    read_file: path => @fs.read_binary(path),
    read_link: path => {
      raise PlatformError::unsupported(
        module_name="FileSystem",
        method_name="read_link",
        description="read_link is not exposed by moonbitlang/core/async/fs",
        path_or_descriptor=path,
      )
    },
    real_path: path => @fs.realpath(path),
    remove: (path, recursive, force) => {
      @fs.remove(path, recursive~, allow_missing=force)
    },
    rename: (old_path, new_path) => @fs.rename(old_path, new_path, replace=true),
    stat: path => live_stat_impl(path, true),
    symlink: (target, link_path) => @fs.symlink(target~, link_path),
    truncate: (path, length) => live_truncate_path(path, length),
    utimes: (path, _atime, _mtime) => {
      raise PlatformError::unsupported(
        module_name="FileSystem",
        method_name="utimes",
        description="utimes is not exposed by moonbitlang/core/async/fs",
        path_or_descriptor=path,
      )
    },
    watch: (path, recursive) => {
      @Stream.Stream::from_pull((scope, _group) => {
        let watcher = @fs.Watcher::Watcher(path, report_child_event=recursive) catch {
          err =>
            return @Stream.Pull::halt(
              @Concurrent.Cause::fail(
                PlatformError::from_error(
                  err,
                  module_name="FileSystem",
                  method_name="watch",
                  path_or_descriptor=path,
                ),
              ),
            )
        }
        if fs_watch_bind_to_scope(scope, path, () => watcher.close())
          is Some(err) {
          return @Stream.Pull::halt(@Concurrent.Cause::fail(err))
        }
        @Stream.Pull::new(() => {
          match
            (@async.handle_cancellation(() => watcher.wait()) catch {
              err =>
                return Halt(
                  @Concurrent.Cause::fail(
                    PlatformError::from_error(
                      err,
                      module_name="FileSystem",
                      method_name="watch",
                      path_or_descriptor=path,
                    ),
                  ),
                )
            }) {
            Some(events) => {
              let out : Array[WatchEvent] = []
              for ev in events {
                for mapped in live_fs_event_to_watch(ev) {
                  out.push(mapped)
                }
              }
              Emit(out)
            }
            None =>
              Halt(
                @Concurrent.Cause::interrupt(
                  UserRequested("FileSystem.watch cancelled"),
                ),
              )
          }
        })
      })
    },
    write_file: (path, data, flag, mode) => {
      if !flag.can_write() {
        raise PlatformError::system_error(
          PermissionDenied,
          module_name="FileSystem",
          method_name="write_file",
          description="flag \{flag.as_str()} does not allow writing",
          path_or_descriptor=path,
        )
      }
      if !flag.truncates() && !flag.is_append() {
        let handle = @fs.open(
          path,
          mode=live_open_mode(flag),
          append=false,
          create_mode=live_create_mode(flag),
          permission?=mode,
        )
        defer handle.close()
        if !data.is_empty() {
          handle.at(0L).write(data[:])
        }
      } else {
        @fs.write_binary(
          path,
          data[:],
          append=flag.is_append(),
          create_mode=live_create_mode(flag),
          permission?=mode,
        )
      }
    },
  })
}

///|
/// A layer providing `FileSystem::live()` under `FileSystem::tag()`.
pub fn[E] FileSystem::layer_live() -> @Layer.Layer[E] {
  FileSystem::live().layer()
}
