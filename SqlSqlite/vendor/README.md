# Vendored SQLite amalgamation

- Version: 3.49.1
- Files: `sqlite3.c`, `sqlite3.h` (the official amalgamation)
- License: SQLite is dedicated to the public domain (see https://sqlite.org/copyright.html)

These files are used only by the native backend of `SqlSqlite`. The wasm backend
uses moonrun's `moonbitlang/sqlite` host imports; the js backend uses Node.js
`node:sqlite`.
