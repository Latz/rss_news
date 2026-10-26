# sqlite

The one minimal SQLite3 binding (`import sqlite`) for EchoChamber, EntityMesh, NewsGist and feeddaemon: prepare/bind/step/column, `exec`,
`changes`, `lastRowId`, `openDb(path, readOnly)`. Errors raise `SqliteError`. A connection belongs to the thread that opened it.

- Windows: the system's `winsqlite3.dll` (Windows 10 1809+). `-d:staticSqlite` compiles `common/vendor/sqlite/sqlite3.c` into the exe instead (EchoChamber does).
- Linux: the system's `libsqlite3.so.0`, loaded at run time (no headers needed).

Test: `nim c -r --path:src tests/test_sqlite.nim` (also with `-d:staticSqlite`).
