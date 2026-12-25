## Minimal SQLite3 binding, the one for every program (EchoChamber, EntityMesh, NewsGist, feeddaemon).
## Which SQLite is used:
##   Windows   the system's winsqlite3.dll (Windows 10 1809+), loaded by the first call: nothing in the exe, no extra file
##             -d:staticSqlite compiles the amalgamation (common/vendor/sqlite/sqlite3.c) into the exe instead (no DLL)
##   Linux     the system's libsqlite3.so.0, loaded at run time, so neither the build nor the exe needs sqlite headers
## A connection belongs to the thread that opened it.

type
  PDb* = distinct pointer
  PStmt* = distinct pointer
  SqliteError* = object of CatchableError

when defined(staticSqlite):
  {.compile("../../vendor/sqlite/sqlite3.c", "-O2 -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_OMIT_DEPRECATED -DSQLITE_OMIT_SHARED_CACHE -DSQLITE_DEFAULT_MEMSTATUS=0 -DSQLITE_DQS=0 -DSQLITE_TEMP_STORE=2 -DSQLITE_OMIT_PROGRESS_CALLBACK").}
  {.pragma: sq, importc, cdecl.}
else:
  when defined(windows):
    const Lib = "winsqlite3.dll"
  else:
    const Lib = "libsqlite3.so.0"
  {.pragma: sq, importc, cdecl, dynlib: Lib.}

const
  OpenReadOnly = 1'i32
  OpenReadWriteCreate = 6'i32
  SqliteOk = 0'i32
  SqliteRow = 100'i32
  SqliteDone = 101'i32

proc sqlite3_open_v2(filename: cstring, db: ptr PDb, flags: cint, vfs: cstring): cint {.sq.}
proc sqlite3_close(db: PDb): cint {.sq.}
proc sqlite3_exec(db: PDb, sql: cstring, cb, arg: pointer, err: ptr cstring): cint {.sq.}
proc sqlite3_errmsg(db: PDb): cstring {.sq.}
proc sqlite3_prepare_v2(db: PDb, sql: cstring, n: cint, st: ptr PStmt, tail: pointer): cint {.sq.}
proc sqlite3_step(st: PStmt): cint {.sq.}
proc sqlite3_reset(st: PStmt): cint {.sq.}
proc sqlite3_finalize(st: PStmt): cint {.sq.}
proc sqlite3_bind_text(st: PStmt, i: cint, s: cstring, n: cint, d: pointer): cint {.sq.}
proc sqlite3_bind_int64(st: PStmt, i: cint, v: int64): cint {.sq.}
proc sqlite3_bind_double(st: PStmt, i: cint, v: float64): cint {.sq.}
proc sqlite3_bind_null(st: PStmt, i: cint): cint {.sq.}
proc sqlite3_column_text(st: PStmt, i: cint): cstring {.sq.}
proc sqlite3_column_bytes(st: PStmt, i: cint): cint {.sq.}
proc sqlite3_column_int64(st: PStmt, i: cint): int64 {.sq.}
proc sqlite3_column_double(st: PStmt, i: cint): float64 {.sq.}
proc sqlite3_changes(db: PDb): cint {.sq.}
proc sqlite3_last_insert_rowid(db: PDb): int64 {.sq.}
proc sqlite3_busy_timeout(db: PDb, ms: cint): cint {.sq.}

# nimqc:ignore(sink/cast) reason="SQLITE_TRANSIENT is defined as (void*)-1"
const Transient = cast[pointer](-1)

proc isNil*(d: PDb): bool = pointer(d) == nil

proc openDb*(path: string, readOnly = false): PDb =
  var db: PDb
  let flags = if readOnly: OpenReadOnly else: OpenReadWriteCreate
  if sqlite3_open_v2(path.cstring, addr db, cint(flags), nil) != SqliteOk:
    let msg = if db.isNil: "out of memory" else: $sqlite3_errmsg(db)
    if not db.isNil: discard sqlite3_close(db)
    raise newException(SqliteError, "open " & path & ": " & msg)
  discard sqlite3_busy_timeout(db, 5000)
  db

proc close*(db: PDb) = discard sqlite3_close(db)

proc exec*(db: PDb, sql: string) =
  var err: cstring
  if sqlite3_exec(db, sql.cstring, nil, nil, addr err) != SqliteOk:
    raise newException(SqliteError, $sqlite3_errmsg(db))

proc prepare*(db: PDb, sql: string): PStmt =
  if sqlite3_prepare_v2(db, sql.cstring, cint(sql.len), addr result, nil) != SqliteOk:
    raise newException(SqliteError, $sqlite3_errmsg(db))

proc finalize*(st: PStmt) = discard sqlite3_finalize(st)
proc reset*(st: PStmt) = discard sqlite3_reset(st)
proc changes*(db: PDb): int = int(sqlite3_changes(db))
proc lastRowId*(db: PDb): int64 = sqlite3_last_insert_rowid(db)

proc bindText*(st: PStmt, i: int, s: string) =
  discard sqlite3_bind_text(st, cint(i), s.cstring, cint(s.len), Transient)
proc bindInt*(st: PStmt, i: int, v: int64) = discard sqlite3_bind_int64(st, cint(i), v)
proc bindFloat*(st: PStmt, i: int, v: float64) = discard sqlite3_bind_double(st, cint(i), v)
proc bindNull*(st: PStmt, i: int) = discard sqlite3_bind_null(st, cint(i))

proc step*(st: PStmt): bool =
  ## true = a row is available, false = done
  let rc = sqlite3_step(st)
  if rc == SqliteRow: true
  elif rc == SqliteDone: false
  else: raise newException(SqliteError, "step failed (" & $rc & ")")

proc colText*(st: PStmt, i: int): string =
  let p = sqlite3_column_text(st, cint(i))
  if p == nil: return ""
  let n = int(sqlite3_column_bytes(st, cint(i)))
  result = newString(n)
  if n > 0: copyMem(addr result[0], p, n)
proc colInt*(st: PStmt, i: int): int64 = sqlite3_column_int64(st, cint(i))
proc colFloat*(st: PStmt, i: int): float64 = sqlite3_column_double(st, cint(i))
