## SQLite access through the system DLL `winsqlite3.dll` (ships with Windows 10+, FTS5 included), so PaperRadar needs no
## SQLite DLL of its own. One connection per thread.
import std/[os, strutils]

type
  Db* = ref object
    h: pointer

  DbError* = object of CatchableError

  DbValKind = enum dvNull, dvInt, dvReal, dvText
  DbVal* = object
    case kind: DbValKind
    of dvNull: discard
    of dvInt: i: int64
    of dvReal: r: float64
    of dvText: s: string

  Row* = seq[string]

const
  SqliteLib = "winsqlite3.dll"
  SqliteOk = 0.cint
  SqliteRow = 100.cint
  SqliteDone = 101.cint

proc sqlite3_open_v2(filename: cstring, db: ptr pointer, flags: cint,
  vfs: cstring): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_close_v2(db: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_errmsg(db: pointer): cstring {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_busy_timeout(db: pointer, ms: cint): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_exec(db: pointer, sql: cstring, cb: pointer, arg: pointer,
  err: ptr cstring): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_free(p: pointer) {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_prepare_v2(db: pointer, sql: cstring, n: cint, stmt: ptr pointer,
  tail: ptr cstring): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_step(stmt: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_finalize(stmt: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_bind_int64(stmt: pointer, i: cint, v: int64): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_bind_text(stmt: pointer, i: cint, v: cstring, n: cint,
  destructor: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_bind_double(stmt: pointer, i: cint, v: float64): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_bind_null(stmt: pointer, i: cint): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_column_count(stmt: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_column_text(stmt: pointer, i: cint): cstring {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_column_bytes(stmt: pointer, i: cint): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_changes(db: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_last_insert_rowid(db: pointer): int64 {.stdcall, dynlib: SqliteLib, importc.}

func dbv*(v: int): DbVal = DbVal(kind: dvInt, i: v.int64)
func dbv*(v: int64): DbVal = DbVal(kind: dvInt, i: v)
func dbv*(v: bool): DbVal = DbVal(kind: dvInt, i: ord(v).int64)
func dbv*(v: float): DbVal = DbVal(kind: dvReal, r: v)
func dbv*(v: float32): DbVal = DbVal(kind: dvReal, r: v.float64)
func dbv*(v: string): DbVal = DbVal(kind: dvText, s: v)
func dbvNull*(): DbVal = DbVal(kind: dvNull)

proc fail(db: Db, what: string) {.noreturn.} =
  raise newException(DbError, what & ": " & $sqlite3_errmsg(db.h))

proc openDb*(path: string): Db =
  ## Opens (and creates) the database; ":memory:" is allowed. File databases use WAL.
  if path != ":memory:":
    createDir(parentDir(path))
  result = Db()
  # READWRITE | CREATE | FULLMUTEX
  if sqlite3_open_v2(path, addr result.h, 0x2 or 0x4 or 0x10000, nil) != SqliteOk:
    let msg = if result.h.isNil: "out of memory" else: $sqlite3_errmsg(result.h)
    if not result.h.isNil: discard sqlite3_close_v2(result.h)
    raise newException(DbError, "cannot open database: " & msg)
  discard sqlite3_busy_timeout(result.h, 5000)
  discard sqlite3_exec(result.h, "PRAGMA foreign_keys=ON;", nil, nil, nil)
  if path != ":memory:":
    discard sqlite3_exec(result.h, "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;", nil, nil, nil)

proc close*(db: Db) =
  if not db.h.isNil:
    discard sqlite3_close_v2(db.h)
    db.h = nil

proc execScript*(db: Db, sql: string) =
  ## One or more statements without parameters.
  var err: cstring
  if sqlite3_exec(db.h, sql, nil, nil, addr err) != SqliteOk:
    let msg = $err
    sqlite3_free(err)
    raise newException(DbError, msg)

proc run(db: Db, sql: string, args: openArray[DbVal], rows: var seq[Row], collect: bool) =
  var stmt: pointer
  if sqlite3_prepare_v2(db.h, sql, -1, addr stmt, nil) != SqliteOk:
    db.fail("prepare")
  defer: discard sqlite3_finalize(stmt)
  for idx, a in args:
    let col = (idx + 1).cint
    let rc =
      case a.kind
      of dvNull: sqlite3_bind_null(stmt, col)
      of dvInt: sqlite3_bind_int64(stmt, col, a.i)
      of dvReal: sqlite3_bind_double(stmt, col, a.r)
      of dvText:  # SQLITE_TRANSIENT: SQLite copies the text
        sqlite3_bind_text(stmt, col, cstring(a.s), a.s.len.cint, cast[pointer](-1))
    if rc != SqliteOk: db.fail("bind")
  while true:
    let rc = sqlite3_step(stmt)
    if rc == SqliteDone: break
    if rc != SqliteRow: db.fail("step")
    if collect:
      var row = newSeq[string](sqlite3_column_count(stmt))
      for c in 0 ..< row.len:
        let t = sqlite3_column_text(stmt, c.cint)
        let n = sqlite3_column_bytes(stmt, c.cint)
        if t.isNil or n <= 0: continue
        row[c] = newString(n)            # explicit length: keeps text with embedded NULs intact
        copyMem(addr row[c][0], t, n)
      rows.add row

proc exec*(db: Db, sql: string, args: varargs[DbVal, dbv]) =
  var none: seq[Row]
  db.run(sql, args, none, false)

proc query*(db: Db, sql: string, args: varargs[DbVal, dbv]): seq[Row] =
  ## NULL becomes "".
  db.run(sql, args, result, true)

proc scalarInt*(db: Db, sql: string, args: varargs[DbVal, dbv]): int64 =
  let rows = db.query(sql, args)
  if rows.len > 0 and rows[0].len > 0 and rows[0][0].len > 0:
    result = parseBiggestInt(rows[0][0])

proc changes*(db: Db): int = sqlite3_changes(db.h).int
proc lastInsertId*(db: Db): int64 = sqlite3_last_insert_rowid(db.h)
