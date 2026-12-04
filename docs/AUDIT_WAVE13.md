# Wave 13 parity audit: SQLite host-engine driver

This slice records the Wave 13 SQLite work against Effect 4.2.0 `@effect/sql` / `@effect/sql-sqlite-node`. It does not cover Redis or AI, and it does not replace earlier wave audits.

**Status words:** fixed / allowlisted / noted / open / verified — same as Wave 10 / 11 / 12.

## Sql: `makeSqliteAcquirers` (mapped)

| Effect export | Outcome |
|---|---|
| `sql/SqlClient.makeSqliteAcquirers` | **fixed:** implemented as `@Sql.SqlClient::make_sqlite_acquirers` in the FFI-free `Sql` package. One shared connection is leased through an internal `MultiSemaphore(1)`. After a failed `COMMIT` cleanup the acquirer is poisoned. `ROLLBACK` issued when no transaction is active is swallowed (`is_no_transaction_error`). Callers pass `acquirer`, `transaction_acquirer`, `on_commit_failure`, and `is_transaction` into `SqlClient::make`. |
| `sql/SqlClient.activeTransactionConnection` | **noted:** unchanged. There is no ambient fiber context; `with_transaction` passes a transaction-bound `SqlClient` to its callback (`SqlClient::in_transaction` reports it). |

Tests: `Sql/sqlite_acquirers_test.mbt` (lease / serialize, inactive `ROLLBACK` swallow).

## SqlSqlite: host-engine `SqliteClient`

`SqlSqlite` is the documented raw-FFI exception (`AGENTS.md`, `README.md`, `moon.mod`, `scripts/check-tree.sh`). FFI stays inside this package. The public client follows Effect `SqliteClient`: `make`, `make_memory`, `scoped`, `layer`, `layer_config`, `close`, and `backup` (`VACUUM INTO`). Writable clients begin with `BEGIN IMMEDIATE` (plain `BEGIN` when `read_only`). WAL is enabled unless `disable_wal` or `read_only` is set. `busy_timeout` defaults to 5 seconds. The MoonBit field is `read_only` because `readonly` is reserved.

| Target | Engine | Outcome |
|---|---|---|
| native | Vendored official SQLite 3.49.1 amalgamation (`SqlSqlite/vendor/`, public domain; no system `libsqlite3`) | **verified:** in-memory and file-backed tests pass. |
| wasm | moonrun `moonbitlang/sqlite` host imports (pinned moonrun) | **verified:** in-memory tests pass. The host has no `sqlite3_get_autocommit` or `sqlite3_last_insert_rowid`; the engine tracks transactions from SQL tags (`engine_note_sql`) and reports `last_insert_rowid` as `0`. |
| js | Node.js 22.5+ `node:sqlite` (`process.getBuiltinModule`) | **verified:** in-memory and file-backed tests pass. |

### Host limits (wasm)

| Area | Outcome |
|---|---|
| `PRAGMA busy_timeout` / `PRAGMA journal_mode = WAL` | **noted:** moonrun's SQLite authorizer returns `SQLITE_AUTH` for these connect pragmas. `configure_connection` skips a host-denied pragma so the client can still open. WAL failures on `:memory:` are also ignored. Native and js still apply the pragmas and fail on unexpected errors. |
| File-backed databases | **noted:** file tests are compiled for native and js only. wasm coverage is in-memory. |
| `last_insert_rowid` | **noted:** always `0` on wasm (API missing on the host). |
| Autocommit | **noted:** wasm `engine_is_transaction` is SQL-tag tracking, not `sqlite3_get_autocommit`. |

### Implementation notes

- Isolated engines: `engine_native.mbt` (C stub + amalgamation, `SQLITE_THREADSAFE=1`, URI + `FULLMUTEX` open flags), `engine_wasm.mbt` (host imports; open uses the host null-handle as VFS), `engine_js.mbt` (handle table on `globalThis`; `js_step` uses `columns().length` so queries call `all()` and DML calls `run()` once; column kind does not call a MoonBit extern from JavaScript).
- `engine_note_sql` is a wasm transaction-tag hook; native and js provide a no-op so call sites stay shared.
- Blob values use `Bytes::from_array` (this toolchain has no `Bytes::make`).
- `backup` is `VACUUM INTO` plus `PRAGMA page_count` on the destination when it can be opened.

Allowlist: no new oracle allowlist entries (this slice has no Effect oracle suite).

## Tests and checks

Recorded 2026-12-04 (Asia/Hong_Kong) in the `wave13-sqlite` worktree, toolchain `moon` 0.1.20261119 / `moonc` v0.10.22+124d61d05 via `PATH`.

| Command | Result |
|---|---|
| `moon test --target native --deny-warn SqlSqlite Sql` | 46 passed, 0 failed |
| `moon test --target wasm --deny-warn SqlSqlite Sql` | 44 passed, 0 failed (no file-backed tests on wasm) |
| `moon test --target js --deny-warn SqlSqlite Sql` | 46 passed, 0 failed |
| `./scripts/concurrent-build.sh check SqlSqlite Sql` | ok (`native`, `wasm`, `js`, `--deny-warn`) |

In-memory coverage (all three targets): `CREATE` / `INSERT` / `SELECT`, parameter binding, `with_transaction` commit and rollback, nested savepoint, unique-constraint classification, `layer_memory`, `layer_config`, sqlite dialect identifier quoting. File-backed coverage (native and js): persist across close/reopen, and backup.
