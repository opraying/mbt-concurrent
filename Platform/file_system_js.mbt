/// - **Overlay**: raii-async — JS target stub for `FileSystem::live()` reporting `PlatformError` `Unsupported`.

///|
fn js_fs_unsupported(method_name : String, path : String) -> PlatformError {
  PlatformError::unsupported(
    module_name="FileSystem",
    method_name~,
    description="live file system is not supported on the js target",
    path_or_descriptor=path,
  )
}

///|
/// The live operating-system `FileSystem` backed by `moonbitlang/core/async/fs` on
/// `native` and `wasm` (on `js`, every operation fails with `PlatformError` `Unsupported`).
pub fn FileSystem::live() -> FileSystem {
  FileSystem::make({
    access: (path, _, _) => raise js_fs_unsupported("access", path),
    chmod: (path, _) => raise js_fs_unsupported("chmod", path),
    chown: (path, _, _) => raise js_fs_unsupported("chown", path),
    copy_file: (path, _) => raise js_fs_unsupported("copy_file", path),
    link: (path, _) => raise js_fs_unsupported("link", path),
    lstat: path => raise js_fs_unsupported("lstat", path),
    make_directory: (path, _, _) => {
      raise js_fs_unsupported("make_directory", path)
    },
    make_temp_directory: (_, prefix) => {
      raise js_fs_unsupported("make_temp_directory", prefix)
    },
    open: (path, _, _) => raise js_fs_unsupported("open", path),
    read_directory_entries: path => {
      raise js_fs_unsupported("read_directory_entries", path)
    },
    read_file: path => raise js_fs_unsupported("read_file", path),
    read_link: path => raise js_fs_unsupported("read_link", path),
    real_path: path => raise js_fs_unsupported("real_path", path),
    remove: (path, _, _) => raise js_fs_unsupported("remove", path),
    rename: (path, _) => raise js_fs_unsupported("rename", path),
    stat: path => raise js_fs_unsupported("stat", path),
    symlink: (path, _) => raise js_fs_unsupported("symlink", path),
    truncate: (path, _) => raise js_fs_unsupported("truncate", path),
    utimes: (path, _, _) => raise js_fs_unsupported("utimes", path),
    watch: (path, _) => @Stream.Stream::fail(js_fs_unsupported("watch", path)),
    write_file: (path, _, _, _) => raise js_fs_unsupported("write_file", path),
  })
}

///|
/// A layer providing `FileSystem::live()` under `FileSystem::tag()`.
pub fn[E] FileSystem::layer_live() -> @Layer.Layer[E] {
  FileSystem::live().layer()
}
