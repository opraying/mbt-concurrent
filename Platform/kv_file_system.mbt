/// - **Overlay**: raii-async — File-system backed atomic `@Persistence.KeyValueStore`, `.env`/directory `@Config.ConfigProvider` loaders, and Effect-v4 `UserDirectories`.

///|
let kv_hex_chars : FixedArray[Char] = [
  '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'A', 'B', 'C', 'D', 'E', 'F',
]

///|
fn kv_is_unreserved_byte(b : Byte) -> Bool {
  let v = b.to_int()
  (v >= 0x30 && v <= 0x39) ||
  (v >= 0x41 && v <= 0x5A) ||
  (v >= 0x61 && v <= 0x7A) ||
  v == 0x2D || // -
  v == 0x5F || // _
  v == 0x7E || // ~
  v == 0x2E // .
}

///|
fn kv_encode_key(key : String) -> Result[String, @Persistence.StoreError] {
  if key.is_empty() || key == "." || key == ".." {
    return Err(@Persistence.StoreError::CodecError("Invalid key: \{key}"))
  }
  let bytes = @utf8.encode(key[:])
  let sb = StringBuilder()
  for idx = 0; idx < bytes.length(); idx = idx + 1 {
    let b = bytes[idx]
    let v = b.to_int()
    // Encode a leading '.' so valid keys can never collide with internal `.kv-tmp-*` files.
    if kv_is_unreserved_byte(b) && !(idx == 0 && v == 0x2E) {
      sb.write_char(Int32::unsafe_to_char(v))
    } else {
      sb.write_char('%')
      sb.write_char(kv_hex_chars[(v >> 4) & 0x0F])
      sb.write_char(kv_hex_chars[v & 0x0F])
    }
  }
  Ok(sb.to_string())
}

///|
fn kv_hex_nibble(c : Char) -> Int32? {
  if c >= '0' && c <= '9' {
    Some(c.to_int() - '0'.to_int())
  } else if c >= 'a' && c <= 'f' {
    Some(c.to_int() - 'a'.to_int() + 10)
  } else if c >= 'A' && c <= 'F' {
    Some(c.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn kv_decode_key(filename : String) -> String? {
  if filename.has_prefix(".kv-tmp-") {
    return None
  }
  let chars : Array[Char] = []
  for c in filename {
    chars.push(c)
  }
  let out : Array[Byte] = []
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '%' {
      if i + 2 >= chars.length() {
        return None
      }
      match (kv_hex_nibble(chars[i + 1]), kv_hex_nibble(chars[i + 2])) {
        (Some(hi), Some(lo)) => {
          out.push((hi * 16 + lo).to_byte())
          i += 3
        }
        _ => return None
      }
    } else {
      let encoded = @utf8.encode(chars[i].to_string()[:])
      for b in encoded {
        out.push(b)
      }
      i += 1
    }
  }
  Some(@utf8.decode(Bytes::from_array(out))) catch {
    _ => None
  }
}

///|
fn[A] kv_map_fs_outcome(
  out : @Concurrent.Outcome[A, PlatformError],
) -> @Concurrent.Outcome[A, @Persistence.StoreError] {
  out.map_error(err => @Persistence.StoreError::BackendError(err.message()))
}

///|
/// Remove the temporary file `tmp` of a `set` that did not commit, shielded from
/// cancellation by the caller's `defer` so a cancelled write cannot leave it behind.
async fn kv_discard_uncommitted(
  fs : FileSystem,
  tmp : String,
  committed : Ref[Bool],
) -> Unit noraise {
  if !committed.val {
    ignore(fs.remove(tmp, force=true))
  }
}

///|
/// Build a crash-safe, file-system backed `@Persistence.KeyValueStore` storing each key
/// as a percent-encoded file inside `directory` and writing atomically via temporary file
/// + rename. Works identically over `FileSystem::live()` and `FileSystem::memory()`.
///
/// Key case follows the underlying file system. On a case-insensitive volume (the
/// macOS APFS default) keys that differ only in letter case, such as `"Key"` and
/// `"key"`, map to the same file and share one entry. Case-sensitive volumes and
/// `FileSystem::memory()` keep them apart.
pub async fn key_value_store_file_system(
  fs : FileSystem,
  directory : String,
) -> @Concurrent.Outcome[@Persistence.KeyValueStore, PlatformError] noraise {
  let p = Path::posix()
  match fs.exists(directory) {
    Success(true) => ()
    Success(false) =>
      match fs.make_directory(directory, recursive=true) {
        Success(_) => ()
        other => return other.map(_ => @Persistence.KeyValueStore::memory())
      }
    other => return other.map(_ => @Persistence.KeyValueStore::memory())
  }
  let store = @Persistence.KeyValueStore::custom(
    get=key => {
      let encoded = match kv_encode_key(key) {
        Ok(k) => k
        Err(e) => return Failure(e)
      }
      let target = p.join([directory, encoded][:])
      match fs.read_file(target) {
        Success(bytes) => Success(Some(bytes))
        Failure(err) =>
          if err.is_not_found() {
            Success(None)
          } else {
            Failure(@Persistence.StoreError::BackendError(err.message()))
          }
        other => kv_map_fs_outcome(other.map(b => Some(b)))
      }
    },
    set=(key, value) => {
      let encoded = match kv_encode_key(key) {
        Ok(k) => k
        Err(e) => return Failure(e)
      }
      match fs.make_directory(directory, recursive=true) {
        Success(_) => ()
        other => return kv_map_fs_outcome(other)
      }
      let tmp = p.join([directory, ".kv-tmp-\{fs_unique_name()}"][:])
      let target = p.join([directory, encoded][:])
      // Until the rename commits, any exit (a failed or partial write, a failed rename,
      // or cancellation) removes the temporary file so no `.kv-tmp-*` debris is left.
      let committed = Ref(false)
      defer @async.protect_from_cancel(() => {
        kv_discard_uncommitted(fs, tmp, committed)
      })
      match fs.write_file(tmp, value[:], flag=WX) {
        Success(_) => ()
        other => return kv_map_fs_outcome(other)
      }
      match fs.rename(tmp, target) {
        Success(_) => {
          committed.val = true
          Success(())
        }
        other => kv_map_fs_outcome(other)
      }
    },
    remove=key => {
      let encoded = match kv_encode_key(key) {
        Ok(k) => k
        Err(e) => return Failure(e)
      }
      let target = p.join([directory, encoded][:])
      match fs.remove(target, force=false) {
        Success(_) => Success(true)
        Failure(err) =>
          if err.is_not_found() {
            Success(false)
          } else {
            Failure(@Persistence.StoreError::BackendError(err.message()))
          }
        other => kv_map_fs_outcome(other.map(_ => false))
      }
    },
    keys=() => {
      match fs.read_directory(directory) {
        Success(files) => {
          let out : Array[String] = []
          for file in files {
            if kv_decode_key(file) is Some(decoded) {
              out.push(decoded)
            }
          }
          out.sort()
          Success(out)
        }
        Failure(err) =>
          if err.is_not_found() {
            Success([])
          } else {
            Failure(@Persistence.StoreError::BackendError(err.message()))
          }
        other => kv_map_fs_outcome(other)
      }
    },
    clear=() => {
      match fs.remove(directory, recursive=true, force=true) {
        Success(_) =>
          kv_map_fs_outcome(fs.make_directory(directory, recursive=true))
        other => kv_map_fs_outcome(other)
      }
    },
  )
  Success(store)
}

///|
let kv_service_tag : @Layer.ServiceTag[@Persistence.KeyValueStore] = @Layer.ServiceTag::new(
  "Platform.KeyValueStore",
)

///|
/// The `@Layer.ServiceTag` under which a `@Persistence.KeyValueStore` is registered in a
/// `@Layer.Context`.
pub fn key_value_store_tag() -> @Layer.ServiceTag[@Persistence.KeyValueStore] {
  kv_service_tag
}

///|
/// Build a `@Layer.Layer[PlatformError]` providing a file-system backed
/// `@Persistence.KeyValueStore` at `directory`, resolving `FileSystem` from the layer
/// context (Effect `KeyValueStore.layerFileSystem`).
#alias(layer_file_system)
pub fn layer_kv_file_system(directory : String) -> @Layer.Layer[PlatformError] {
  @Layer.Layer::from_async(kv_service_tag, ctx => {
    match ctx.get(FileSystem::tag()) {
      Some(fs) => key_value_store_file_system(fs, directory)
      None =>
        Failure(
          PlatformError::bad_argument(
            module_name="KeyValueStore",
            method_name="layer_kv_file_system",
            description="FileSystem service is missing from Layer Context",
          ),
        )
    }
  })
}

///|
/// Open (or create) `path` on `fs` in append mode and return a scoped `@Observe.Logger`
/// that formats each `LogEntry` with `format` (default `LogEntry::to_console_line`),
/// buffers lines synchronously, and flushes all buffered lines before closing the file
/// handle when `scope` closes (Effect `Logger.toFile` parity).
#alias(to_file)
pub async fn logger_to_file(
  fs : FileSystem,
  path : String,
  scope : @Async.AsyncScope,
  format? : (@Observe.LogEntry) -> String,
) -> @Concurrent.Outcome[@Observe.Logger, PlatformError] noraise {
  let buffer : Array[String] = []
  let acquired = scope.acquire_release(
    "Platform.logger_to_file",
    () => fs.call("open", path, () => (fs.ops.open)(path, A, None)),
    (file, _exit) => {
      let mut flush_err : String? = None
      if !buffer.is_empty() {
        let sb = StringBuilder()
        for line in buffer {
          sb.write_string(line)
          sb.write_char('\n')
        }
        buffer.clear()
        let payload = @utf8.encode(sb.to_string()[:])
        match file.write_all(payload[:]) {
          Success(_) => ()
          Failure(err) | FailureWithCleanup(err, _) =>
            flush_err = Some(
              "flushing log file \{path} failed: \{err.message()}",
            )
          Interrupted(_) | InterruptedWithCleanup(_, _) =>
            flush_err = Some("flushing log file \{path} interrupted")
          Defect(d) =>
            flush_err = Some("flushing log file \{path} defected: \{d.message}")
        }
      }
      let close_err : String? = try {
        (file.backend.close)()
        None
      } catch {
        err => Some("closing \{path} failed: \{@debug.to_string(err)}")
      }
      match (flush_err, close_err) {
        (Some(fe), Some(ce)) => Err("\{fe}; \{ce}")
        (Some(fe), None) => Err(fe)
        (None, Some(ce)) => Err(ce)
        (None, None) => Ok(())
      }
    },
  )
  acquired.map(_file => {
    @Observe.Logger::from_sink(line => buffer.push(line), format?)
  })
}

///|
/// Load a `.env` file via `fs` and construct a pure `@Config.ConfigProvider` by
/// delegating parsing and optional variable expansion to `@Config` (Effect
/// `ConfigProvider.fromDotEnv`).
pub async fn config_provider_from_dot_env_file(
  fs : FileSystem,
  path~ : String = ".env",
  expand_variables~ : Bool = true,
  preserve_empty_strings~ : Bool = false,
) -> @Concurrent.Outcome[@Config.ConfigProvider, PlatformError] noraise {
  match fs.read_file_string(path) {
    Success(contents) =>
      Success(
        @Config.ConfigProvider::from_dot_env_contents(
          contents[:],
          expand_variables~,
          preserve_empty_strings~,
        ),
      )
    other => other.map(_ => @Config.ConfigProvider::from_entries([][:]))
  }
}

///|
/// Load a directory tree of files via `fs` (e.g. mounted Kubernetes secrets) into a pure
/// `@Config.ConfigProvider` where each file's relative path segments form the config path
/// and its trimmed UTF-8 content is the value (Effect `ConfigProvider.fromDir`).
pub async fn config_provider_from_dir(
  fs : FileSystem,
  root_path~ : String = "/",
) -> @Concurrent.Outcome[@Config.ConfigProvider, PlatformError] noraise {
  let p = Path::posix()
  let entries = match fs.read_directory(root_path, recursive=true) {
    Success(es) => es
    other => return other.map(_ => @Config.ConfigProvider::from_entries([][:]))
  }
  let pairs : Array[(String, String)] = []
  for rel in entries {
    let full = p.join([root_path, rel][:])
    match fs.stat(full) {
      Success(info) =>
        if info.file_type is File {
          match fs.read_file_string(full) {
            Success(text) => pairs.push((rel, text.trim().to_owned()))
            other =>
              return other.map(_ => @Config.ConfigProvider::from_entries([][:]))
          }
        }
      other =>
        return other.map(_ => @Config.ConfigProvider::from_entries([][:]))
    }
  }
  Success(@Config.ConfigProvider::from_entries(pairs[:], path_delim="/"))
}

///|
/// Host operating-system family used by `UserDirectories` path resolution.
#derive(Eq, @debug.Debug)
pub(all) enum HostPlatform {
  Linux
  MacOS
  Windows
}

///|
/// Detect the current host platform from `moonbitlang/core/async` (defaults to `Linux` on `js`).
pub fn HostPlatform::current() -> HostPlatform {
  host_platform_current()
}

///|
/// Parse a platform identifier (`"linux"`, `"darwin"` / `"macos"`, `"win32"` / `"windows"`).
pub fn HostPlatform::from_name(name : StringView) -> HostPlatform? {
  match name {
    "linux" => Some(Linux)
    "darwin" | "macos" => Some(MacOS)
    "win32" | "windows" => Some(Windows)
    _ => None
  }
}

///|
/// Service resolving standard per-user application directories (`home`, `config`, `data`,
/// `cache`, `state`) following XDG / macOS / Windows conventions (Effect
/// `persistence/UserDirectories`).
pub struct UserDirectories {
  priv platform : HostPlatform
  priv env_override : Map[String, String]?
}

///|
/// Construct a `UserDirectories` resolver for `platform` (defaults to the host platform)
/// using `env` when provided or `@env.get_env_vars()` on each call (Effect
/// `UserDirectories.make`).
pub fn UserDirectories::make(
  platform~ : HostPlatform = HostPlatform::current(),
  env? : Map[String, String],
) -> UserDirectories {
  { platform, env_override: env.map(m => m.copy()), }
}

///|
/// Construct a `UserDirectories` resolver from a platform name string (`"linux"`,
/// `"darwin"`, `"win32"`).
pub fn UserDirectories::from_platform(
  platform : StringView,
  env? : Map[String, String],
) -> UserDirectories raise PlatformError {
  match HostPlatform::from_name(platform) {
    Some(p) => UserDirectories::make(platform=p, env?)
    None =>
      raise PlatformError::bad_argument(
        module_name="UserDirectories",
        method_name="from_platform",
        description="unsupported platform name: \{platform}",
      )
  }
}

///|
fn ud_is_absolute(platform : HostPlatform, path : String) -> Bool {
  match platform {
    Windows => {
      if path.has_prefix("\\") || path.has_prefix("/") {
        return true
      }
      let chars : Array[Char] = []
      for c in path {
        chars.push(c)
        if chars.length() >= 3 {
          break
        }
      }
      chars.length() >= 3 &&
      (
        (chars[0] >= 'a' && chars[0] <= 'z') ||
        (chars[0] >= 'A' && chars[0] <= 'Z')
      ) &&
      chars[1] == ':' &&
      (chars[2] == '\\' || chars[2] == '/')
    }
    Linux | MacOS => Path::posix().is_absolute(path)
  }
}

///|
fn ud_trim_trailing_seps(platform : HostPlatform, path : String) -> String {
  let chars : Array[Char] = []
  for c in path {
    chars.push(c)
  }
  let mut end = chars.length()
  while end > 0 {
    let c = chars[end - 1]
    let is_sep = match platform {
      Windows => c == '\\' || c == '/'
      Linux | MacOS => c == '/'
    }
    if is_sep {
      end -= 1
    } else {
      break
    }
  }
  let sb = StringBuilder()
  for i = 0; i < end; i = i + 1 {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
fn ud_join(
  platform : HostPlatform,
  base : String,
  segments : ArrayView[String],
) -> String {
  let sep = match platform {
    Windows => "\\"
    Linux | MacOS => "/"
  }
  let sb = StringBuilder()
  sb.write_string(ud_trim_trailing_seps(platform, base))
  for seg in segments {
    sb.write_string(sep)
    sb.write_string(seg)
  }
  sb.to_string()
}

///|
fn UserDirectories::read_env(self : UserDirectories, key : String) -> String? {
  let vars = match self.env_override {
    Some(m) => m
    None => @env.get_env_vars()
  }
  match vars.get(key) {
    Some(v) => if v.is_empty() { None } else { Some(v) }
    None => None
  }
}

///|
fn UserDirectories::home_var(self : UserDirectories) -> String {
  match self.platform {
    Windows => "USERPROFILE"
    Linux | MacOS => "HOME"
  }
}

///|
fn UserDirectories::not_found(
  self : UserDirectories,
  method_name : String,
) -> PlatformError {
  PlatformError::system_error(
    NotFound,
    module_name="UserDirectories",
    method_name~,
    description="\{self.home_var()} is not set",
  )
}

///|
/// Resolve the current user's home directory (`HOME` on POSIX, `USERPROFILE` on Windows).
pub fn UserDirectories::home(
  self : UserDirectories,
) -> String raise PlatformError {
  match self.read_env(self.home_var()) {
    Some(h) => h
    None => raise self.not_found("home")
  }
}

///|
fn UserDirectories::resolve_kind(
  self : UserDirectories,
  kind : String,
  xdg_var : String,
  app_name : StringView,
) -> String raise PlatformError {
  let app = app_name.to_owned()
  if self.read_env(xdg_var) is Some(xdg) && ud_is_absolute(self.platform, xdg) {
    return ud_join(self.platform, xdg, [app][:])
  }
  match self.platform {
    Windows => {
      let app_data_var = if kind == "config" || kind == "data" {
        "APPDATA"
      } else {
        "LOCALAPPDATA"
      }
      let base = match self.read_env(app_data_var) {
        Some(v) if ud_is_absolute(Windows, v) => v
        _ =>
          match self.read_env("USERPROFILE") {
            Some(home) =>
              ud_join(
                Windows,
                home,
                [
                  "AppData",
                  if kind == "config" || kind == "data" {
                    "Roaming"
                  } else {
                    "Local"
                  },
                ][:],
              )
            None => raise self.not_found(kind)
          }
      }
      if kind == "cache" {
        ud_join(Windows, base, [app, "Cache"][:])
      } else {
        ud_join(Windows, base, [app][:])
      }
    }
    MacOS =>
      match self.read_env("HOME") {
        Some(home) => {
          let sub = if kind == "cache" {
            "Caches"
          } else {
            "Application Support"
          }
          ud_join(MacOS, home, ["Library", sub, app][:])
        }
        None => raise self.not_found(kind)
      }
    Linux =>
      match self.read_env("HOME") {
        Some(home) => {
          let segs : Array[String] = match kind {
            "config" => [".config", app]
            "data" => [".local", "share", app]
            "cache" => [".cache", app]
            _ => [".local", "state", app]
          }
          ud_join(Linux, home, segs[:])
        }
        None => raise self.not_found(kind)
      }
  }
}

///|
/// Resolve the per-user configuration directory for `app_name`.
pub fn UserDirectories::config(
  self : UserDirectories,
  app_name : StringView,
) -> String raise PlatformError {
  self.resolve_kind("config", "XDG_CONFIG_HOME", app_name)
}

///|
/// Resolve the per-user persistent data directory for `app_name`.
pub fn UserDirectories::data(
  self : UserDirectories,
  app_name : StringView,
) -> String raise PlatformError {
  self.resolve_kind("data", "XDG_DATA_HOME", app_name)
}

///|
/// Resolve the per-user cache directory for `app_name`.
pub fn UserDirectories::cache(
  self : UserDirectories,
  app_name : StringView,
) -> String raise PlatformError {
  self.resolve_kind("cache", "XDG_CACHE_HOME", app_name)
}

///|
/// Resolve the per-user state directory for `app_name`.
pub fn UserDirectories::state(
  self : UserDirectories,
  app_name : StringView,
) -> String raise PlatformError {
  self.resolve_kind("state", "XDG_STATE_HOME", app_name)
}

///|
let user_directories_tag : @Layer.ServiceTag[UserDirectories] = @Layer.ServiceTag::new(
  "Platform.UserDirectories",
)

///|
/// The `@Layer.ServiceTag` under which `UserDirectories` is registered in a `@Layer.Context`.
pub fn UserDirectories::tag() -> @Layer.ServiceTag[UserDirectories] {
  user_directories_tag
}

///|
/// A layer providing this `UserDirectories` resolver under `UserDirectories::tag()`.
pub fn[E] UserDirectories::layer(self : UserDirectories) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(user_directories_tag, self)
}

///|
/// A layer providing `UserDirectories` for the host platform under `UserDirectories::tag()`.
pub fn[E] UserDirectories::layer_live() -> @Layer.Layer[E] {
  @Layer.Layer::sync(user_directories_tag, () => UserDirectories::make())
}

///|
/// A layer providing `UserDirectories` for an explicit `platform` (Effect
/// `UserDirectories.layerPlatform`).
pub fn[E] UserDirectories::layer_platform(
  platform : HostPlatform,
) -> @Layer.Layer[E] {
  @Layer.Layer::sync(user_directories_tag, () => {
    UserDirectories::make(platform~)
  })
}
