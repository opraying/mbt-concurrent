/// - **Overlay**: sum-view — Effect-v4 `PlatformError` (`BadArgument` / `SystemError`) mapped from `moonbitlang/core/async` OS and IO errors.

///|
/// Reason tag of a `PlatformError::SystemError` (Effect `SystemErrorTag`), plus
/// `Unsupported` for operations the current target or `moonbitlang/core` cannot perform.
#derive(Eq, @debug.Debug)
pub(all) enum SystemErrorKind {
  AlreadyExists
  BadResource
  Busy
  DirectoryNotEmpty
  InvalidData
  NotFound
  PermissionDenied
  TimedOut
  UnexpectedEof
  Unknown
  WouldBlock
  WriteZero
  Unsupported
}

///|
pub impl Show for SystemErrorKind with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend SystemErrorKind with Show::{output, to_string}

///|
/// Error raised by every platform service (Effect `PlatformError`): either a
/// `BadArgument` (the caller passed something invalid) or a `SystemError` (the operating
/// system or runtime refused the operation). `module_name` / `method_name` name the
/// service and operation, `cause` holds the rendered underlying error when there is one.
#derive(Eq, @debug.Debug)
pub(all) suberror PlatformError {
  BadArgument(
    module_name~ : String,
    method_name~ : String,
    description~ : String,
    cause~ : String?,
  )
  SystemError(
    kind~ : SystemErrorKind,
    module_name~ : String,
    method_name~ : String,
    description~ : String,
    syscall~ : String?,
    path_or_descriptor~ : String?,
    cause~ : String?,
  )
}

///|
/// Construct a `PlatformError::SystemError` (Effect `PlatformError.systemError`).
pub fn PlatformError::system_error(
  kind : SystemErrorKind,
  module_name~ : String,
  method_name~ : String,
  description~ : String = "",
  syscall? : String,
  path_or_descriptor? : String,
  cause? : String,
) -> PlatformError {
  SystemError(
    kind~,
    module_name~,
    method_name~,
    description~,
    syscall~,
    path_or_descriptor~,
    cause~,
  )
}

///|
/// Construct a `PlatformError::BadArgument` (Effect `PlatformError.badArgument`).
pub fn PlatformError::bad_argument(
  module_name~ : String,
  method_name~ : String,
  description~ : String = "",
  cause? : String,
) -> PlatformError {
  BadArgument(module_name~, method_name~, description~, cause~)
}

///|
/// Construct the `SystemError` reported when an operation is not available on the current
/// target or not exposed by `moonbitlang/core` (kind `Unsupported`).
pub fn PlatformError::unsupported(
  module_name~ : String,
  method_name~ : String,
  description~ : String = "operation is not supported on this target",
  path_or_descriptor? : String,
) -> PlatformError {
  SystemError(
    kind=Unsupported,
    module_name~,
    method_name~,
    description~,
    syscall=None,
    path_or_descriptor~,
    cause=None,
  )
}

///|
/// Human-readable message in Effect's format: `Module.method: description` for a
/// `BadArgument` and `Kind: Module.method (path): description` for a `SystemError`.
pub fn PlatformError::message(self : PlatformError) -> String {
  match self {
    BadArgument(module_name~, method_name~, description~, ..) =>
      if description.is_empty() {
        "\{module_name}.\{method_name}"
      } else {
        "\{module_name}.\{method_name}: \{description}"
      }
    SystemError(
      kind~,
      module_name~,
      method_name~,
      description~,
      path_or_descriptor~,
      ..
    ) => {
      let sb = StringBuilder()
      sb.write_string("\{kind}: \{module_name}.\{method_name}")
      if path_or_descriptor is Some(p) {
        sb.write_string(" (\{p})")
      }
      if !description.is_empty() {
        sb.write_string(": \{description}")
      }
      sb.to_string()
    }
  }
}

///|
pub impl Show for PlatformError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
pub extend PlatformError with Show::{output, to_string}

///|
/// The `SystemErrorKind` of a `SystemError`, or `None` for a `BadArgument`.
pub fn PlatformError::kind(self : PlatformError) -> SystemErrorKind? {
  match self {
    SystemError(kind~, ..) => Some(kind)
    BadArgument(..) => None
  }
}

///|
/// Whether this is a `SystemError` with kind `NotFound`.
pub fn PlatformError::is_not_found(self : PlatformError) -> Bool {
  self.kind() == Some(NotFound)
}

///|
/// Whether this is a `SystemError` with kind `Unsupported`.
pub fn PlatformError::is_unsupported(self : PlatformError) -> Bool {
  self.kind() == Some(Unsupported)
}

///|
fn pe_os_kind(kind : @os_error.Kind, raw_code : Int32) -> SystemErrorKind {
  match kind {
    NotFound => NotFound
    AlreadyExists => AlreadyExists
    AccessDenied => PermissionDenied
    NotDirectory => BadResource
    NotEmpty => DirectoryNotEmpty
    OperationNotSupported => Unsupported
    ConnectionRefused => Unknown
    _ =>
      // EPERM, EBUSY and EISDIR share their numbers on Linux and macOS; ELOOP does not
      // (40 on Linux, 62 on macOS). Effect maps ELOOP to `BadResource`.
      match raw_code {
        1 => PermissionDenied
        16 => Busy
        21 => BadResource
        code if code == pe_eloop_code() => BadResource
        _ => Unknown
      }
  }
}

///|
fn pe_eloop_code() -> Int32 {
  match HostPlatform::current() {
    Linux => 40
    MacOS => 62
    Windows => -1
  }
}

///|
/// Map any raised error onto a `PlatformError` attributed to `module_name.method_name`:
/// a `PlatformError` passes through unchanged; `@os_error.OsError` maps by kind
/// (`NotFound`, `AlreadyExists`, `AccessDenied` to `PermissionDenied`, `NotDirectory` to
/// `BadResource`, `NotEmpty` (ENOTEMPTY) to `DirectoryNotEmpty`, `EPERM` to
/// `PermissionDenied`, `EBUSY` to `Busy`, `EISDIR`
/// and `ELOOP` to `BadResource`, as Effect's Node mapping does); `@io.ReaderError` /
/// `@io.WriterError` map to `UnexpectedEof` / `InvalidData` or their transport error;
/// anything else is `Unknown`.
pub fn PlatformError::from_error(
  err : Error,
  module_name~ : String,
  method_name~ : String,
  path_or_descriptor? : String,
) -> PlatformError {
  match err {
    BadArgument(module_name=m, method_name=n, description~, cause~) =>
      BadArgument(module_name=m, method_name=n, description~, cause~)
    SystemError(
      kind~,
      module_name=m,
      method_name=n,
      description~,
      syscall~,
      path_or_descriptor=p,
      cause~,
    ) =>
      SystemError(
        kind~,
        module_name=m,
        method_name=n,
        description~,
        syscall~,
        path_or_descriptor=p,
        cause~,
      )
    @os_error.OsError(kind, raw_code~, context~) =>
      SystemError(
        kind=pe_os_kind(kind, raw_code),
        module_name~,
        method_name~,
        description=err.to_string(),
        syscall=Some(context),
        path_or_descriptor~,
        cause=Some(@debug.to_string(err)),
      )
    @io.ReaderError::UnexpectedEof =>
      SystemError(
        kind=UnexpectedEof,
        module_name~,
        method_name~,
        description="unexpected end of input",
        syscall=None,
        path_or_descriptor~,
        cause=None,
      )
    @io.ReaderError::MalformedText =>
      SystemError(
        kind=InvalidData,
        module_name~,
        method_name~,
        description="input is not valid UTF-8",
        syscall=None,
        path_or_descriptor~,
        cause=None,
      )
    @io.ReaderError::TransportError(inner, ..) =>
      PlatformError::from_error(
        inner,
        module_name~,
        method_name~,
        path_or_descriptor?,
      )
    @io.WriterError::TransportError(inner, ..) =>
      PlatformError::from_error(
        inner,
        module_name~,
        method_name~,
        path_or_descriptor?,
      )
    @io.PipeClosed =>
      SystemError(
        kind=BadResource,
        module_name~,
        method_name~,
        description="pipe closed",
        syscall=None,
        path_or_descriptor~,
        cause=None,
      )
    other =>
      SystemError(
        kind=Unknown,
        module_name~,
        method_name~,
        description=@debug.to_string(other),
        syscall=None,
        path_or_descriptor~,
        cause=Some(@debug.to_string(other)),
      )
  }
}

///|
/// Run `f` under the repo's async conventions: cancellation becomes `Interrupted` and
/// any raised error becomes `Failure(PlatformError)` attributed to `module_name.method_name`.
async fn[A] pf_run(
  module_name : String,
  method_name : String,
  path : String?,
  f : async () -> @Concurrent.Outcome[A, PlatformError],
) -> @Concurrent.Outcome[A, PlatformError] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("\{module_name}.\{method_name} cancelled before start"),
    )
  }
  match
    (@async.handle_cancellation(() => f()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Failure(
            PlatformError::from_error(
              err,
              module_name~,
              method_name~,
              path_or_descriptor?=path,
            ),
          ),
        )
    }) {
    Some(out) => out
    None =>
      @Concurrent.Outcome::Interrupted(
        UserRequested("\{module_name}.\{method_name} cancelled"),
      )
  }
}
