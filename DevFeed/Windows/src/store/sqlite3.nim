## Minimal binding to a statically linked SQLite amalgamation (common/vendor/sqlite/sqlite3.c, shared with EchoChamber).
import std/os

const vendorDir = currentSourcePath().parentDir.parentDir.parentDir / ".." / ".." / "common" / "vendor" / "sqlite"

{.compile(vendorDir / "sqlite3.c",
  "-Os -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_FTS5 -DSQLITE_OMIT_LOAD_EXTENSION " &
  "-DSQLITE_DEFAULT_MEMSTATUS=0 -DSQLITE_OMIT_DEPRECATED -DSQLITE_DQS=0 " &
  "-DSQLITE_OMIT_SHARED_CACHE -DSQLITE_OMIT_PROGRESS_CALLBACK -DSQLITE_USE_ALLOCA " &
  "-DSQLITE_DEFAULT_WAL_SYNCHRONOUS=1").}

type
  Sqlite* = ptr object
  Stmt* = ptr object

const
  SQLITE_OK* = 0'i32
  SQLITE_ROW* = 100'i32
  SQLITE_DONE* = 101'i32
  SQLITE_OPEN_READWRITE* = 0x2'i32
  SQLITE_OPEN_CREATE* = 0x4'i32
  SQLITE_OPEN_NOMUTEX* = 0x8000'i32

proc sqlite3_open_v2*(file: cstring, db: ptr Sqlite, flags: int32, vfs: cstring): int32 {.importc, cdecl.}
proc sqlite3_close*(db: Sqlite): int32 {.importc, cdecl.}
proc sqlite3_exec*(db: Sqlite, sql: cstring, cb, arg: pointer, err: ptr cstring): int32 {.importc, cdecl.}
proc sqlite3_free*(p: pointer) {.importc, cdecl.}
proc sqlite3_errmsg*(db: Sqlite): cstring {.importc, cdecl.}
proc sqlite3_prepare_v2*(db: Sqlite, sql: cstring, n: int32, st: ptr Stmt, tail: pointer): int32 {.importc, cdecl.}
proc sqlite3_step*(s: Stmt): int32 {.importc, cdecl.}
proc sqlite3_reset*(s: Stmt): int32 {.importc, cdecl.}
proc sqlite3_finalize*(s: Stmt): int32 {.importc, cdecl.}
proc sqlite3_bind_text*(s: Stmt, i: int32, v: cstring, n: int32, d: pointer): int32 {.importc, cdecl.}
proc sqlite3_bind_int64*(s: Stmt, i: int32, v: int64): int32 {.importc, cdecl.}
proc sqlite3_column_text*(s: Stmt, i: int32): cstring {.importc, cdecl.}
proc sqlite3_column_bytes*(s: Stmt, i: int32): int32 {.importc, cdecl.}
proc sqlite3_column_int64*(s: Stmt, i: int32): int64 {.importc, cdecl.}
proc sqlite3_changes*(db: Sqlite): int32 {.importc, cdecl.}
proc sqlite3_busy_timeout*(db: Sqlite, ms: int32): int32 {.importc, cdecl.}

type DbError* = object of CatchableError

let SQLITE_TRANSIENT* = cast[pointer](-1)

proc check*(db: Sqlite, rc: int32) =
  if rc != SQLITE_OK and rc != SQLITE_ROW and rc != SQLITE_DONE:
    raise newException(DbError, $sqlite3_errmsg(db) & " (rc=" & $rc & ")")

proc exec*(db: Sqlite, sql: string) =
  var err: cstring
  let rc = sqlite3_exec(db, sql.cstring, nil, nil, addr err)
  if rc != SQLITE_OK:
    let m = $err
    sqlite3_free(err)
    raise newException(DbError, m & " in: " & sql[0 ..< min(sql.len, 60)])

proc prepare*(db: Sqlite, sql: string): Stmt =
  check(db, sqlite3_prepare_v2(db, sql.cstring, int32(sql.len), addr result, nil))

proc bindText*(s: Stmt, i: int, v: string) =
  discard sqlite3_bind_text(s, int32(i), v.cstring, int32(v.len), SQLITE_TRANSIENT)

proc bindInt*(s: Stmt, i: int, v: int64) =
  discard sqlite3_bind_int64(s, int32(i), v)

proc colText*(s: Stmt, i: int): string =
  let n = sqlite3_column_bytes(s, int32(i))
  let p = sqlite3_column_text(s, int32(i))
  if n > 0 and p != nil:
    result = newString(n)
    copyMem(addr result[0], p, n)

proc colInt*(s: Stmt, i: int): int64 = sqlite3_column_int64(s, int32(i))
