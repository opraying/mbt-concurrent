/// - **Overlay**: raii-async — In-memory `FileSystem` backend supporting files, directories, symlinks, positioned `File` handles, and `WatchEvent` notifications across all targets.

///|
priv enum MemNode {
  File(MemFileData)
  Dir(MemDirData)
  SymLink(MemLinkData)
}

///|
priv struct MemLockState {
  holders : Map[Int32, FileLockMode]
  changed : @async.Cond
}

///|
fn mem_new_lock_state() -> MemLockState {
  { holders: Map([]), changed: @async.Cond::Cond(), }
}

///|
fn mem_lock_can_acquire(
  lock_state : MemLockState,
  handle_id : Int32,
  mode : FileLockMode,
) -> Bool {
  for other_id, other_mode in lock_state.holders {
    if other_id != handle_id {
      match (mode, other_mode) {
        (Exclusive, _) => return false
        (Shared, Exclusive) => return false
        (Shared, Shared) => ()
      }
    }
  }
  true
}

///|
priv struct MemFileData {
  mut data : Array[Byte]
  mut mode : Int32
  mut atime : Int64
  mut mtime : Int64
  birthtime : Int64
  lock_state : MemLockState
}

///|
priv struct MemDirData {
  mut mode : Int32
  mut atime : Int64
  mut mtime : Int64
  birthtime : Int64
}

///|
priv struct MemLinkData {
  target : String
  mut atime : Int64
  mut mtime : Int64
  birthtime : Int64
}

///|
priv struct MemFsState {
  nodes : Map[String, MemNode]
  events : @Async.PubSub[WatchEvent]
  mut next_handle_id : Int32
}

///|
fn mem_now_ms() -> Int64 {
  @env.now().reinterpret_as_int64()
}

///|
fn mem_strip_trailing_slash(norm : String) -> String {
  if norm.length() > 1 && norm.has_suffix("/") {
    norm[0:norm.length() - 1].to_owned()
  } else {
    norm
  }
}

///|
fn mem_requires_dir(raw_path : String) -> Bool {
  let p = Path::posix()
  let trimmed = if raw_path.is_empty() { "/" } else { raw_path }
  let abs = if p.is_absolute(trimmed) { trimmed } else { "/" + trimmed }
  let norm = p.normalize(abs)
  norm.length() > 1 && norm.has_suffix("/")
}

///|
fn mem_norm(path : String) -> String {
  let p = Path::posix()
  let trimmed = if path.is_empty() { "/" } else { path }
  let abs = if p.is_absolute(trimmed) { trimmed } else { "/" + trimmed }
  mem_strip_trailing_slash(p.normalize(abs))
}

///|
fn mem_parent(norm_path : String) -> String {
  Path::posix().dirname(norm_path)
}

///|
fn mem_sys_err(
  kind : SystemErrorKind,
  method_name : String,
  path : String,
  description : String,
) -> PlatformError {
  PlatformError::system_error(
    kind,
    module_name="FileSystem",
    method_name~,
    description~,
    path_or_descriptor=path,
  )
}

///|
fn mem_resolve_path(
  state : MemFsState,
  raw_path : String,
  follow_final : Bool,
  method_name : String,
) -> String raise PlatformError {
  let p = Path::posix()
  let must_be_dir = mem_requires_dir(raw_path)
  let effective_follow = follow_final || must_be_dir
  let mut cur = mem_norm(raw_path)
  let mut hops = 0
  while true {
    if cur == "/" {
      return "/"
    }
    let parts : Array[String] = []
    for seg in cur.split("/") {
      let s = seg.to_owned()
      if !s.is_empty() {
        parts.push(s)
      }
    }
    let mut prefix = ""
    let mut redirected = false
    for idx = 0; idx < parts.length(); idx = idx + 1 {
      let is_last = idx == parts.length() - 1
      let next = if prefix.is_empty() {
        "/" + parts[idx]
      } else {
        prefix + "/" + parts[idx]
      }
      match state.nodes.get(next) {
        Some(SymLink(link)) if !is_last || effective_follow => {
          hops += 1
          if hops > 40 {
            raise mem_sys_err(
              BadResource,
              method_name,
              raw_path,
              "too many levels of symbolic links",
            )
          }
          let base_dir = if prefix.is_empty() { "/" } else { prefix }
          let target_abs = if p.is_absolute(link.target) {
            p.normalize(link.target)
          } else {
            p.resolve([base_dir, link.target][:])
          }
          let rest_parts : Array[String] = [target_abs]
          for j = idx + 1; j < parts.length(); j = j + 1 {
            rest_parts.push(parts[j])
          }
          cur = mem_norm(p.join(rest_parts[:]))
          redirected = true
          break
        }
        Some(File(_)) if !is_last =>
          raise mem_sys_err(
            BadResource,
            method_name,
            raw_path,
            "path component is not a directory",
          )
        Some(File(_)) if is_last && must_be_dir =>
          raise mem_sys_err(
            BadResource,
            method_name,
            raw_path,
            "path is not a directory",
          )
        _ => ()
      }
      prefix = next
    }
    if !redirected {
      return cur
    }
  }
  cur
}

///|
fn mem_node_info(node : MemNode) -> FileInfo {
  match node {
    File(f) =>
      {
        file_type: File,
        size: f.data.length().to_int64(),
        mtime: Some(f.mtime),
        atime: Some(f.atime),
        birthtime: Some(f.birthtime),
        mode: Some(f.mode),
        uid: None,
        gid: None,
      }
    Dir(d) =>
      {
        file_type: Directory,
        size: 0L,
        mtime: Some(d.mtime),
        atime: Some(d.atime),
        birthtime: Some(d.birthtime),
        mode: Some(d.mode),
        uid: None,
        gid: None,
      }
    SymLink(l) =>
      {
        file_type: SymbolicLink,
        size: l.target.length().to_int64(),
        mtime: Some(l.mtime),
        atime: Some(l.atime),
        birthtime: Some(l.birthtime),
        mode: Some(0o777),
        uid: None,
        gid: None,
      }
  }
}

///|
fn mem_bytes_to_array(bytes : Bytes) -> Array[Byte] {
  let out : Array[Byte] = Array(capacity=bytes.length())
  for b in bytes {
    out.push(b)
  }
  out
}

///|
fn mem_ensure_parent_dir(
  state : MemFsState,
  resolved : String,
  method_name : String,
) -> Unit raise PlatformError {
  let parent = mem_parent(resolved)
  match state.nodes.get(parent) {
    Some(Dir(_)) => ()
    Some(_) =>
      raise mem_sys_err(
        BadResource,
        method_name,
        resolved,
        "parent path is not a directory",
      )
    None =>
      raise mem_sys_err(
        NotFound,
        method_name,
        resolved,
        "parent directory does not exist",
      )
  }
}

///|
fn mem_is_under(path : String, dir : String) -> Bool {
  if dir == "/" {
    path != "/" && path.has_prefix("/")
  } else {
    path.has_prefix(dir + "/")
  }
}

///|
fn mem_direct_child_name(path : String, dir : String) -> String? {
  if !mem_is_under(path, dir) {
    return None
  }
  let rest = if dir == "/" {
    path[1:].to_owned()
  } else {
    path[dir.length() + 1:].to_owned()
  }
  if rest.contains("/") || rest.is_empty() {
    None
  } else {
    Some(rest)
  }
}

///|
fn mem_open_file_node(
  state : MemFsState,
  raw_path : String,
  flag : OpenFlag,
  mode : Int32?,
  method_name : String,
) -> (String, MemFileData) raise PlatformError {
  let resolved = mem_resolve_path(state, raw_path, true, method_name)
  let now = mem_now_ms()
  match state.nodes.get(resolved) {
    Some(File(f)) => {
      if flag.is_exclusive() {
        raise mem_sys_err(
          AlreadyExists,
          method_name,
          raw_path,
          "file already exists",
        )
      }
      if flag.truncates() {
        f.data = []
        f.mtime = now
      }
      (resolved, f)
    }
    Some(Dir(_)) =>
      raise mem_sys_err(
        BadResource,
        method_name,
        raw_path,
        "path is a directory",
      )
    Some(SymLink(_)) =>
      raise mem_sys_err(
        BadResource,
        method_name,
        raw_path,
        "unresolved symbolic link",
      )
    None => {
      if !flag.creates() {
        raise fs_not_found(method_name, raw_path)
      }
      mem_ensure_parent_dir(state, resolved, method_name)
      let f : MemFileData = {
        data: [],
        mode: mode.unwrap_or(0o644),
        atime: now,
        mtime: now,
        birthtime: now,
        lock_state: mem_new_lock_state(),
      }
      state.nodes[resolved] = File(f)
      ignore(state.events.publish(Create(resolved)))
      (resolved, f)
    }
  }
}

///|
fn mem_watch_matches(
  event : WatchEvent,
  base : String,
  recursive : Bool,
) -> Bool {
  let path = match event {
    Create(p) | Update(p) | Remove(p) => p
  }
  if path == base {
    return true
  }
  if recursive {
    mem_is_under(path, base)
  } else {
    mem_direct_child_name(path, base) is Some(_)
  }
}

///|
/// An in-memory `FileSystem` backed by a map of virtual files, directories and symbolic
/// links; works identically on `native`, `wasm` and `js` (for tests and sandboxes).
pub fn FileSystem::memory() -> FileSystem {
  let now = mem_now_ms()
  let nodes : Map[String, MemNode] = Map([
    ("/", Dir({ mode: 0o755, atime: now, mtime: now, birthtime: now, })),
    ("/tmp", Dir({ mode: 0o777, atime: now, mtime: now, birthtime: now, })),
  ])
  let state : MemFsState = {
    nodes,
    events: @Async.PubSub::new(),
    next_handle_id: 0,
  }
  FileSystem::make({
    access: (path, readable, writable) => {
      let resolved = mem_resolve_path(state, path, true, "access")
      match state.nodes.get(resolved) {
        Some(node) => {
          let m = match node {
            File(f) => f.mode
            Dir(d) => d.mode
            SymLink(_) => 0o777
          }
          if readable && (m & 0o444) == 0 {
            raise mem_sys_err(
              PermissionDenied,
              "access",
              path,
              "path is not readable",
            )
          }
          if writable && (m & 0o222) == 0 {
            raise mem_sys_err(
              PermissionDenied,
              "access",
              path,
              "path is not writable",
            )
          }
        }
        None => raise fs_not_found("access", path)
      }
    },
    chmod: (path, mode) => {
      let resolved = mem_resolve_path(state, path, true, "chmod")
      match state.nodes.get(resolved) {
        Some(File(f)) => f.mode = mode
        Some(Dir(d)) => d.mode = mode
        Some(SymLink(_)) => ()
        None => raise fs_not_found("chmod", path)
      }
    },
    chown: (path, _uid, _gid) => {
      let resolved = mem_resolve_path(state, path, true, "chown")
      guard state.nodes.contains(resolved) else {
        raise fs_not_found("chown", path)
      }
    },
    copy_file: (from_path, to_path) => {
      let src = mem_resolve_path(state, from_path, true, "copy_file")
      let dst = mem_resolve_path(state, to_path, true, "copy_file")
      let data = match state.nodes.get(src) {
        Some(File(f)) => f.data.copy()
        Some(_) =>
          raise mem_sys_err(
            BadResource,
            "copy_file",
            from_path,
            "source is not a regular file",
          )
        None => raise fs_not_found("copy_file", from_path)
      }
      mem_ensure_parent_dir(state, dst, "copy_file")
      let ts = mem_now_ms()
      let existed = state.nodes.contains(dst)
      state.nodes[dst] = File({
        data,
        mode: 0o644,
        atime: ts,
        mtime: ts,
        birthtime: ts,
        lock_state: mem_new_lock_state(),
      })
      ignore(
        state.events.publish(if existed { Update(dst) } else { Create(dst) }),
      )
    },
    link: (from_path, to_path) => {
      let src = mem_resolve_path(state, from_path, true, "link")
      let dst = mem_norm(to_path)
      match state.nodes.get(src) {
        Some(File(f)) => {
          if state.nodes.contains(dst) {
            raise mem_sys_err(
              AlreadyExists,
              "link",
              to_path,
              "destination already exists",
            )
          }
          mem_ensure_parent_dir(state, dst, "link")
          state.nodes[dst] = File(f)
          ignore(state.events.publish(Create(dst)))
        }
        Some(_) =>
          raise mem_sys_err(
            BadResource,
            "link",
            from_path,
            "cannot hard-link non-file",
          )
        None => raise fs_not_found("link", from_path)
      }
    },
    lstat: path => {
      let resolved = mem_resolve_path(state, path, false, "lstat")
      match state.nodes.get(resolved) {
        Some(node) => mem_node_info(node)
        None => raise fs_not_found("lstat", path)
      }
    },
    make_directory: (path, recursive, mode) => {
      let norm = mem_norm(path)
      if state.nodes.get(norm) is Some(node) {
        match node {
          Dir(_) =>
            if recursive {
              return ()
            } else {
              raise mem_sys_err(
                AlreadyExists,
                "make_directory",
                path,
                "directory already exists",
              )
            }
          _ =>
            raise mem_sys_err(
              AlreadyExists,
              "make_directory",
              path,
              "path already exists and is not a directory",
            )
        }
      }
      let ts = mem_now_ms()
      let perm = mode.unwrap_or(0o755)
      if recursive {
        let mut cur = ""
        for seg in norm.split("/") {
          let s = seg.to_owned()
          if s.is_empty() {
            continue
          }
          cur = cur + "/" + s
          match state.nodes.get(cur) {
            Some(Dir(_)) => ()
            Some(_) =>
              raise mem_sys_err(
                BadResource,
                "make_directory",
                cur,
                "ancestor is not a directory",
              )
            None => {
              state.nodes[cur] = Dir({
                mode: perm,
                atime: ts,
                mtime: ts,
                birthtime: ts,
              })
              ignore(state.events.publish(Create(cur)))
            }
          }
        }
      } else {
        mem_ensure_parent_dir(state, norm, "make_directory")
        state.nodes[norm] = Dir({
          mode: perm,
          atime: ts,
          mtime: ts,
          birthtime: ts,
        })
        ignore(state.events.publish(Create(norm)))
      }
    },
    make_temp_directory: (directory, prefix) => {
      let base = mem_norm(directory.unwrap_or("/tmp"))
      match state.nodes.get(base) {
        Some(Dir(_)) => ()
        _ =>
          raise mem_sys_err(
            NotFound,
            "make_temp_directory",
            base,
            "base directory does not exist",
          )
      }
      let name = fs_join(base, "\{prefix}-\{fs_unique_name()}")
      let ts = mem_now_ms()
      state.nodes[name] = Dir({
        mode: 0o700,
        atime: ts,
        mtime: ts,
        birthtime: ts,
      })
      ignore(state.events.publish(Create(name)))
      name
    },
    open: (path, flag, mode) => {
      let (resolved, file_data) = mem_open_file_node(
        state, path, flag, mode, "open",
      )
      state.next_handle_id += 1
      let handle_id = state.next_handle_id
      let closed = Ref(false)
      let ensure_open = (method_name : String) => {
        if closed.val {
          raise mem_sys_err(
            BadResource,
            method_name,
            path,
            "file handle is closed",
          )
        }
      }
      let release_lock = () => {
        if file_data.lock_state.holders.contains(handle_id) {
          file_data.lock_state.holders.remove(handle_id)
          file_data.lock_state.changed.broadcast()
        }
      }
      let try_acquire_lock = (lock_mode : FileLockMode) => {
        if mem_lock_can_acquire(file_data.lock_state, handle_id, lock_mode) {
          let was_exclusive = file_data.lock_state.holders.get(handle_id)
            is Some(Exclusive)
          file_data.lock_state.holders[handle_id] = lock_mode
          if was_exclusive && lock_mode is Shared {
            file_data.lock_state.changed.broadcast()
          }
          true
        } else {
          false
        }
      }
      File::make(
        {
          stat: () => {
            ensure_open("File.stat")
            mem_node_info(File(file_data))
          },
          sync: () => ensure_open("File.sync"),
          read_at: (pos, len) => {
            ensure_open("File.read")
            if pos < 0L {
              raise PlatformError::bad_argument(
                module_name="FileSystem",
                method_name="File.read_at",
                description="position must not be negative",
              )
            }
            if !flag.can_read() {
              raise mem_sys_err(
                PermissionDenied,
                "File.read",
                path,
                "file was not opened for reading",
              )
            }
            let total = file_data.data.length().to_int64()
            if pos >= total || len <= 0 {
              return b""
            }
            let start = pos.to_int()
            let avail = file_data.data.length() - start
            let count = if len < avail { len } else { avail }
            let out : Array[Byte] = Array(capacity=count)
            for i = 0; i < count; i = i + 1 {
              out.push(file_data.data[start + i])
            }
            file_data.atime = mem_now_ms()
            Bytes::from_array(out)
          },
          write_at: (pos, bytes) => {
            ensure_open("File.write")
            if pos < 0L {
              raise PlatformError::bad_argument(
                module_name="FileSystem",
                method_name="File.write_at",
                description="position must not be negative",
              )
            }
            if !flag.can_write() {
              raise mem_sys_err(
                PermissionDenied,
                "File.write",
                path,
                "file was not opened for writing",
              )
            }
            let start = pos.to_int()
            let needed = start + bytes.length()
            while file_data.data.length() < needed {
              file_data.data.push(b'\x00')
            }
            for i = 0; i < bytes.length(); i = i + 1 {
              file_data.data[start + i] = bytes[i]
            }
            file_data.mtime = mem_now_ms()
            ignore(state.events.publish(Update(resolved)))
            bytes.length()
          },
          append: bytes => {
            ensure_open("File.write")
            if !flag.can_write() {
              raise mem_sys_err(
                PermissionDenied,
                "File.write",
                path,
                "file was not opened for writing",
              )
            }
            for b in bytes {
              file_data.data.push(b)
            }
            file_data.mtime = mem_now_ms()
            ignore(state.events.publish(Update(resolved)))
            bytes.length()
          },
          truncate: length => {
            ensure_open("File.truncate")
            if length < 0L {
              raise PlatformError::bad_argument(
                module_name="FileSystem",
                method_name="File.truncate",
                description="length must not be negative",
              )
            }
            if !flag.can_write() {
              raise mem_sys_err(
                PermissionDenied,
                "File.truncate",
                path,
                "file was not opened for writing",
              )
            }
            let target = length.to_int()
            if target < file_data.data.length() {
              file_data.data = file_data.data[:target].to_owned()
            } else {
              while file_data.data.length() < target {
                file_data.data.push(b'\x00')
              }
            }
            file_data.mtime = mem_now_ms()
            ignore(state.events.publish(Update(resolved)))
          },
          close: () => {
            closed.val = true
            release_lock()
          },
        },
        path~,
        append=flag.is_append(),
      ).with_lock_ops({
        lock: lock_mode => {
          ensure_open("File.lock")
          while !try_acquire_lock(lock_mode) {
            file_data.lock_state.changed.wait()
            ensure_open("File.lock")
          }
        },
        try_lock: lock_mode => {
          ensure_open("File.try_lock")
          try_acquire_lock(lock_mode)
        },
        unlock: () => {
          ensure_open("File.unlock")
          release_lock()
        },
      })
    },
    read_directory_entries: path => {
      let resolved = mem_resolve_path(
        state, path, true, "read_directory_entries",
      )
      match state.nodes.get(resolved) {
        Some(Dir(_)) => ()
        Some(_) =>
          raise mem_sys_err(
            BadResource,
            "read_directory_entries",
            path,
            "path is not a directory",
          )
        None => raise fs_not_found("read_directory_entries", path)
      }
      let out : Array[DirectoryEntry] = []
      for k, v in state.nodes {
        if mem_direct_child_name(k, resolved) is Some(name) {
          let file_type : FileType = match v {
            File(_) => File
            Dir(_) => Directory
            SymLink(_) => SymbolicLink
          }
          out.push({ name, file_type, })
        }
      }
      out.sort_by((a, b) => a.name.compare(b.name))
      out
    },
    read_file: path => {
      let resolved = mem_resolve_path(state, path, true, "read_file")
      match state.nodes.get(resolved) {
        Some(File(f)) => {
          f.atime = mem_now_ms()
          Bytes::from_array(f.data)
        }
        Some(_) =>
          raise mem_sys_err(
            BadResource,
            "read_file",
            path,
            "path is not a regular file",
          )
        None => raise fs_not_found("read_file", path)
      }
    },
    read_link: path => {
      let resolved = mem_resolve_path(state, path, false, "read_link")
      match state.nodes.get(resolved) {
        Some(SymLink(l)) => l.target
        Some(_) =>
          raise mem_sys_err(
            BadResource,
            "read_link",
            path,
            "path is not a symbolic link",
          )
        None => raise fs_not_found("read_link", path)
      }
    },
    real_path: path => {
      let resolved = mem_resolve_path(state, path, true, "real_path")
      guard state.nodes.contains(resolved) else {
        raise fs_not_found("real_path", path)
      }
      resolved
    },
    remove: (path, recursive, force) => {
      let resolved = mem_resolve_path(state, path, false, "remove") catch {
        err => if force && err.is_not_found() { return () } else { raise err }
      }
      guard state.nodes.get(resolved) is Some(node) else {
        if force {
          return ()
        } else {
          raise fs_not_found("remove", path)
        }
      }
      if resolved == "/" {
        raise mem_sys_err(
          PermissionDenied,
          "remove",
          path,
          "cannot remove root directory",
        )
      }
      match node {
        Dir(_) => {
          let children : Array[String] = []
          for k, _ in state.nodes {
            if mem_is_under(k, resolved) {
              children.push(k)
            }
          }
          if !children.is_empty() && !recursive {
            raise mem_sys_err(
              BadResource,
              "remove",
              path,
              "directory is not empty",
            )
          }
          for c in children {
            state.nodes.remove(c)
            ignore(state.events.publish(Remove(c)))
          }
          state.nodes.remove(resolved)
          ignore(state.events.publish(Remove(resolved)))
        }
        _ => {
          state.nodes.remove(resolved)
          ignore(state.events.publish(Remove(resolved)))
        }
      }
    },
    rename: (old_path, new_path) => {
      let src = mem_resolve_path(state, old_path, false, "rename")
      let dst = mem_norm(new_path)
      guard state.nodes.get(src) is Some(node) else {
        raise fs_not_found("rename", old_path)
      }
      if src == dst {
        return ()
      }
      mem_ensure_parent_dir(state, dst, "rename")
      match node {
        Dir(_) => {
          let moved : Array[(String, MemNode)] = []
          for k, v in state.nodes {
            if k == src || mem_is_under(k, src) {
              moved.push((k, v))
            }
          }
          for item in moved {
            state.nodes.remove(item.0)
          }
          for item in moved {
            let suffix = item.0[src.length():].to_owned()
            let target_key = dst + suffix
            state.nodes[target_key] = item.1
          }
        }
        _ => {
          state.nodes.remove(src)
          state.nodes[dst] = node
        }
      }
      ignore(state.events.publish(Remove(src)))
      ignore(state.events.publish(Create(dst)))
    },
    stat: path => {
      let resolved = mem_resolve_path(state, path, true, "stat")
      match state.nodes.get(resolved) {
        Some(node) => mem_node_info(node)
        None => raise fs_not_found("stat", path)
      }
    },
    symlink: (target, link_path) => {
      let dst = mem_norm(link_path)
      if state.nodes.contains(dst) {
        raise mem_sys_err(
          AlreadyExists,
          "symlink",
          link_path,
          "link path already exists",
        )
      }
      mem_ensure_parent_dir(state, dst, "symlink")
      let ts = mem_now_ms()
      state.nodes[dst] = SymLink({
        target,
        atime: ts,
        mtime: ts,
        birthtime: ts,
      })
      ignore(state.events.publish(Create(dst)))
    },
    truncate: (path, length) => {
      if length < 0L {
        raise PlatformError::bad_argument(
          module_name="FileSystem",
          method_name="truncate",
          description="length must not be negative",
        )
      }
      let resolved = mem_resolve_path(state, path, true, "truncate")
      match state.nodes.get(resolved) {
        Some(File(f)) => {
          let target = length.to_int()
          if target < f.data.length() {
            f.data = f.data[:target].to_owned()
          } else {
            while f.data.length() < target {
              f.data.push(b'\x00')
            }
          }
          f.mtime = mem_now_ms()
          ignore(state.events.publish(Update(resolved)))
        }
        Some(_) =>
          raise mem_sys_err(
            BadResource,
            "truncate",
            path,
            "path is not a regular file",
          )
        None => raise fs_not_found("truncate", path)
      }
    },
    utimes: (path, atime, mtime) => {
      let resolved = mem_resolve_path(state, path, true, "utimes")
      match state.nodes.get(resolved) {
        Some(File(f)) => {
          f.atime = atime
          f.mtime = mtime
        }
        Some(Dir(d)) => {
          d.atime = atime
          d.mtime = mtime
        }
        Some(SymLink(l)) => {
          l.atime = atime
          l.mtime = mtime
        }
        None => raise fs_not_found("utimes", path)
      }
    },
    watch: (path, recursive) => {
      let base = mem_norm(path)
      @Stream.Stream::from_pull((scope, _group) => {
        let sub = state.events.subscribe()
        ignore(
          scope.add_finalizer("FileSystem.watch", _ => {
            sub.unsubscribe()
            Ok(())
          }),
        )
        @Stream.Pull::new(() => {
          while true {
            match sub.recv() {
              Some(ev) =>
                if mem_watch_matches(ev, base, recursive) {
                  return Emit([ev])
                }
              None => return End
            }
          }
          End
        })
      })
    },
    write_file: (path, data, flag, mode) => {
      if !flag.can_write() {
        raise mem_sys_err(
          PermissionDenied,
          "write_file",
          path,
          "flag \{flag.as_str()} does not allow writing",
        )
      }
      let (resolved, file_data) = mem_open_file_node(
        state, path, flag, mode, "write_file",
      )
      if flag.is_append() {
        for b in data {
          file_data.data.push(b)
        }
      } else if flag.truncates() {
        file_data.data = mem_bytes_to_array(data)
      } else {
        // Non-truncating offset-0 overwrite (e.g. RPlus / "r+").
        let needed = data.length()
        while file_data.data.length() < needed {
          file_data.data.push(b'\x00')
        }
        for i = 0; i < needed; i = i + 1 {
          file_data.data[i] = data[i]
        }
      }
      file_data.mtime = mem_now_ms()
      ignore(state.events.publish(Update(resolved)))
    },
  })
}

///|
/// A layer providing a fresh in-memory `FileSystem` under `FileSystem::tag()`.
pub fn[E] FileSystem::layer_memory() -> @Layer.Layer[E] {
  @Layer.Layer::sync(fs_service_tag, () => FileSystem::memory())
}
