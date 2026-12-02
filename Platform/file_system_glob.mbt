/// - **Overlay**: raii-async — Effect-v4 `FileSystem.glob`: walks a directory tree with a `@Data.PathFilter` (ignore files, selections, restrictions), pruning directories no rule can keep and probing literal names instead of listing.

///|
fn fs_glob_is_missing(err : PlatformError) -> Bool {
  err.kind() is Some(NotFound | BadResource)
}

///|
fn fs_glob_is_ignorable(err : PlatformError) -> Bool {
  fs_glob_is_missing(err) || err.kind() is Some(PermissionDenied)
}

///|
fn fs_glob_join(parent : String, name : String) -> String {
  if parent == "" {
    name
  } else {
    parent + "/" + name
  }
}

///|
priv struct FsGlobChild {
  relative : String
  cursor : @Data.PathFilterCursor
}

///|
priv struct FsGlobWalk {
  fs : FileSystem
  root : String
}

///|
fn FsGlobWalk::to_fs_path(self : FsGlobWalk, relative : String) -> String {
  if relative == "" {
    if self.root == "" {
      "."
    } else {
      self.root
    }
  } else if self.root == "" {
    relative
  } else {
    fs_join(self.root, relative)
  }
}

///|
// Whether `path` itself is a symbolic link (`lstat`, which every backend
// supports, unlike `read_link`); a failing `lstat` means it is not.
async fn FsGlobWalk::is_link(
  self : FsGlobWalk,
  path : String,
) -> @Concurrent.Outcome[Bool, PlatformError] noraise {
  match self.fs.lstat(path) {
    Success(info) => Success(info.file_type is SymbolicLink)
    Failure(_) | FailureWithCleanup(_, _) => Success(false)
    other => other.map(_ => false)
  }
}

///|
// The type of a probed literal name, keeping broken links so probes agree with
// listings and reporting a link to a directory as a link.
async fn FsGlobWalk::probe(
  self : FsGlobWalk,
  parent : String,
  name : String,
) -> @Concurrent.Outcome[DirectoryEntry?, PlatformError] noraise {
  let path = self.to_fs_path(fs_glob_join(parent, name))
  let file_type : FileType? = match self.fs.stat(path) {
    Success(info) => Some(info.file_type)
    Failure(err) | FailureWithCleanup(err, _) =>
      if err.is_not_found() {
        match self.is_link(path) {
          Success(true) => Some(SymbolicLink)
          Success(false) => None
          other => return other.map(_ => None)
        }
      } else if fs_glob_is_missing(err) {
        None
      } else {
        return Failure(err)
      }
    other => return other.map(_ => None)
  }
  match file_type {
    None => Success(None)
    Some(Directory) =>
      match self.is_link(path) {
        Success(true) => Success(Some({ name, file_type: SymbolicLink, }))
        Success(false) => Success(Some({ name, file_type: Directory, }))
        other => other.map(_ => None)
      }
    Some(t) => Success(Some({ name, file_type: t, }))
  }
}

///|
// Probe the candidate names of a named directory without requiring permission
// to list it; list every other directory. Returns the entries sorted by name
// and whether they were probed.
async fn FsGlobWalk::entries(
  self : FsGlobWalk,
  relative : String,
  candidates : Array[String]?,
  named : Bool,
) -> @Concurrent.Outcome[(Array[DirectoryEntry], Bool), PlatformError] noraise {
  match candidates {
    Some(names) if named => {
      let unique = names.copy()
      unique.sort_by(fs_compare_names)
      unique.dedup()
      let found : Array[DirectoryEntry] = []
      for name in unique {
        match self.probe(relative, name) {
          Success(Some(entry)) => found.push(entry)
          Success(None) => ()
          other => return other.map(_ => ([], true))
        }
      }
      Success((found, true))
    }
    _ =>
      match self.fs.read_directory_entries(self.to_fs_path(relative)) {
        Success(listing) => {
          let sorted = listing.copy()
          sorted.sort_by((a, b) => fs_compare_names(a.name, b.name))
          Success((sorted, false))
        }
        Failure(err) | FailureWithCleanup(err, _) =>
          if (named && fs_glob_is_missing(err)) ||
            (!named && fs_glob_is_ignorable(err)) {
            Success(([], false))
          } else {
            Failure(err)
          }
        other => other.map(_ => ([], false))
      }
  }
}

///|
// Classify one entry; `None` when it is neither kept nor descended into. Only
// entries the listing cannot classify cost a `stat` / `read_link`.
async fn FsGlobWalk::visit(
  self : FsGlobWalk,
  entry : DirectoryEntry,
  parent : String,
  cursor : @Data.PathFilterCursor,
) -> @Concurrent.Outcome[FsGlobChild?, PlatformError] noraise {
  let relative = fs_glob_join(parent, entry.name)
  let child = (next : @Data.PathFilterCursor) => {
    if next.kept() || next.can_descend() {
      Some({ relative, cursor: next, })
    } else {
      None
    }
  }
  match entry.file_type {
    Directory => Success(child(cursor.step(entry.name, directory=true)))
    File => Success(child(cursor.step(entry.name, directory=false)))
    _ => {
      let path = self.to_fs_path(relative)
      let is_directory = match self.fs.stat(path) {
        Success(info) => info.file_type is Directory
        Failure(err) | FailureWithCleanup(err, _) =>
          if fs_glob_is_ignorable(err) {
            false
          } else {
            return Failure(err)
          }
        other => return other.map(_ => None)
      }
      if !is_directory {
        return Success(child(cursor.step(entry.name, directory=false)))
      }
      if entry.file_type is SymbolicLink {
        return Success(
          child(cursor.step(entry.name, directory=true, link=true)),
        )
      }
      match self.is_link(path) {
        Success(link) =>
          Success(child(cursor.step(entry.name, directory=true, link~)))
        other => other.map(_ => None)
      }
    }
  }
}

///|
async fn FsGlobWalk::directory(
  self : FsGlobWalk,
  relative : String,
  cursor : @Data.PathFilterCursor,
  named : Bool,
) -> @Concurrent.Outcome[Array[String], PlatformError] noraise {
  let out : Array[String] = []
  let (listing, probed) = match
    self.entries(relative, cursor.candidates(), named) {
    Success(v) => v
    other => return other.map(_ => out)
  }
  for entry in listing {
    let child = match self.visit(entry, relative, cursor) {
      Success(Some(c)) => c
      Success(None) => continue
      other => return other.map(_ => out)
    }
    if child.cursor.kept() {
      out.push(child.relative)
    }
    if child.cursor.can_descend() {
      match self.directory(child.relative, child.cursor, probed) {
        Success(paths) =>
          for path in paths {
            out.push(path)
          }
        other => return other.map(_ => out)
      }
    }
  }
  Success(out)
}

///|
/// The paths under `root` that `filter` keeps (Effect `FileSystem.glob`), as
/// `/`-separated paths relative to `root` (default: the current directory), in
/// a depth-first walk with each directory's entries sorted by name.
///
/// The walk lists only directories below which a rule can keep a path, probes
/// the literal names a selection such as `src/lib/*.ts` needs instead of
/// listing their parents, and skips subdirectories it cannot read or that
/// disappear. A symbolic link is never a directory to the rules; the walk
/// follows a link to a directory only for an inclusion that reached it through
/// explicit segments (not `**`). `root` itself is never a result. Fails with
/// the `PlatformError` of the root or of a probed directory it cannot read.
pub async fn FileSystem::glob(
  self : FileSystem,
  filter : @Data.PathFilter,
  root~ : String = "",
) -> @Concurrent.Outcome[Array[String], PlatformError] noraise {
  let cursor = filter.cursor()
  if !cursor.can_descend() {
    return Success([])
  }
  let walk : FsGlobWalk = { fs: self, root, }
  walk.directory("", cursor, true)
}

///|
/// `FileSystem::glob` over glob patterns (Effect `FileSystem.glob` with a
/// string or list of strings): patterns include paths, or exclude them after a
/// leading `!`, as in `@Data.PathFilter::from_patterns`. Patterns are relative
/// to `root`; an absolute pattern or one with a `..` segment fails with a
/// `BadArgument` `PlatformError` (Effect treats it as a defect).
pub async fn FileSystem::glob_patterns(
  self : FileSystem,
  patterns : ArrayView[String],
  root~ : String = "",
) -> @Concurrent.Outcome[Array[String], PlatformError] noraise {
  let filter = @Data.PathFilter::from_patterns(patterns) catch {
    err =>
      return Failure(
        PlatformError::bad_argument(
          module_name="FileSystem",
          method_name="glob",
          description=err.message(),
        ),
      )
  }
  self.glob(filter, root~)
}
