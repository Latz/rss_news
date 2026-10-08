## Minimal SQLite3 binding. The amalgamation is compiled straight into the executable (no DLL),
## unless -d:winsqlite is set: then the system's winsqlite3.dll (Windows 10 1809+) is loaded instead.

when defined(winsqlite):
  {.pragma: sq, importc, cdecl, dynlib: "winsqlite3.dll".}
else:
  {.compile("../../vendor/sqlite3.c", "-O2 -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_OMIT_DEPRECATED -DSQLITE_OMIT_SHARED_CACHE -DSQLITE_DEFAULT_MEMSTATUS=0 -DSQLITE_DQS=0 -DSQLITE_TEMP_STORE=2 -DSQLITE_OMIT_PROGRESS_CALLBACK").}
  {.pragma: sq, importc, cdecl.}

type
  PDb* = distinct pointer
  PStmt* = distinct pointer

const
  SQLITE_OK = 0'i32
  SQLITE_ROW = 100'i32
  SQLITE_DONE = 101'i32

proc sqlite3_open(filename: cstring, db: ptr PDb): cint {.sq.}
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
proc sqlite3_column_text(st: PStmt, i: cint): cstring {.sq.}
proc sqlite3_column_bytes(st: PStmt, i: cint): cint {.sq.}
proc sqlite3_column_int64(st: PStmt, i: cint): int64 {.sq.}
proc sqlite3_column_double(st: PStmt, i: cint): float64 {.sq.}
proc sqlite3_changes(db: PDb): cint {.sq.}
proc sqlite3_busy_timeout(db: PDb, ms: cint): cint {.sq.}

type SqliteError* = object of CatchableError

const SqliteTransient = cast[pointer](-1)

proc isNil*(d: PDb): bool = pointer(d) == nil

proc openDb*(path: string): PDb =
  var db: PDb
  if sqlite3_open(path.cstring, addr db) != SQLITE_OK:
    let msg = if db.isNil: "out of memory" else: $sqlite3_errmsg(db)
    if not db.isNil: discard sqlite3_close(db)
    raise newException(SqliteError, "open " & path & ": " & msg)
  discard sqlite3_busy_timeout(db, 5000)
  db

proc close*(db: PDb) = discard sqlite3_close(db)

proc exec*(db: PDb, sql: string) =
  var err: cstring
  if sqlite3_exec(db, sql.cstring, nil, nil, addr err) != SQLITE_OK:
    raise newException(SqliteError, $sqlite3_errmsg(db))

proc prepare*(db: PDb, sql: string): PStmt =
  if sqlite3_prepare_v2(db, sql.cstring, cint(sql.len), addr result, nil) != SQLITE_OK:
    raise newException(SqliteError, $sqlite3_errmsg(db))

proc finalize*(st: PStmt) = discard sqlite3_finalize(st)
proc reset*(st: PStmt) = discard sqlite3_reset(st)
proc changes*(db: PDb): int = int(sqlite3_changes(db))

proc bindText*(st: PStmt, i: int, s: string) =
  discard sqlite3_bind_text(st, cint(i), s.cstring, cint(s.len), SqliteTransient)
proc bindInt*(st: PStmt, i: int, v: int64) = discard sqlite3_bind_int64(st, cint(i), v)
proc bindFloat*(st: PStmt, i: int, v: float64) = discard sqlite3_bind_double(st, cint(i), v)

proc step*(st: PStmt): bool =
  ## true = a row is available, false = done
  let rc = sqlite3_step(st)
  if rc == SQLITE_ROW: true
  elif rc == SQLITE_DONE: false
  else: raise newException(SqliteError, "step failed (" & $rc & ")")

proc colText*(st: PStmt, i: int): string =
  let p = sqlite3_column_text(st, cint(i))
  if p == nil: return ""
  let n = int(sqlite3_column_bytes(st, cint(i)))
  result = newString(n)
  if n > 0: copyMem(addr result[0], p, n)
proc colInt*(st: PStmt, i: int): int64 = sqlite3_column_int64(st, cint(i))
proc colFloat*(st: PStmt, i: int): float64 = sqlite3_column_double(st, cint(i))
