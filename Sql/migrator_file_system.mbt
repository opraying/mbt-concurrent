/// - **Overlay**: raii-async — Effect-v4 `MigratorFileSystem`: loads `<id>_<name>.sql` migration files through the Platform `FileSystem`.

///|
/// Parses a migration file name: `<digits>_<name>.sql` with no other dot.
fn parse_migration_file(file : String) -> (Int32, String)? {
  let base = match file.rev_find("/") {
    Some(i) => file.clamped_view(start=i + 1).to_owned()
    None => file
  }
  guard base.has_suffix(".sql") else { return None }
  let stem = base.clamped_view(end=base.length() - 4).to_owned()
  if stem.contains(".") {
    return None
  }
  parse_migration_key(stem)
}

///|
/// A loader reading SQL migration files named `<id>_<name>.sql` from `directory`
/// (Effect `MigratorFileSystem.fromFileSystem`, which imports JavaScript modules
/// instead). Each file runs as one unprepared statement batch, so it may contain
/// several `;`-separated statements. Other files are ignored. A directory that cannot
/// be read fails with `Failed`; a file that cannot be read fails with `ImportError`
/// when the migration is loaded.
pub fn from_file_system(
  fs : @Platform.FileSystem,
  directory : String,
) -> MigrationLoader {
  () => {
    let names = match fs.read_directory(directory) {
      Success(xs) => xs
      Failure(e) =>
        return Failure(
          MigrationError(
            kind=Failed,
            message="Failed to read migrations directory",
            cause=Some(e.to_string()),
          ),
        )
      other =>
        return relay(other).map_error(_ => {
          SqlFailed(SqlError::unknown("unreachable"))
        })
    }
    let dir = if directory.has_suffix("/") {
      directory.clamped_view(end=directory.length() - 1).to_owned()
    } else {
      directory
    }
    let resolved : Array[ResolvedMigration] = []
    for file in names {
      match parse_migration_file(file) {
        Some((id, name)) => {
          let path = dir + "/" + file
          resolved.push({
            id,
            name,
            load: () => {
              match fs.read_file_string(path) {
                Success(text) => {
                  let run : MigrationRun = client => {
                    client.unsafe_(text).unprepared().map(_ => ())
                  }
                  Success(run)
                }
                Failure(e) =>
                  Failure(
                    MigrationError(
                      kind=ImportError,
                      message="Could not import migration \"\{id}_\{name}\"",
                      cause=Some(e.to_string()),
                    ),
                  )
                other =>
                  relay(other).map_error(_ => {
                    SqlFailed(SqlError::unknown("unreachable"))
                  })
              }
            },
          })
        }
        None => ()
      }
    }
    Success(sort_migrations(resolved))
  }
}
