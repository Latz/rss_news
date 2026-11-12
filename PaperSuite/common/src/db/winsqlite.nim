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
  SqliteLib = when defined(windows): "winsqlite3.dll" else: "libsqlite3.so(|.0)"   # Linux: the system library
  SqliteOk = 0.cint
  SqliteRow = 100.cint
  SqliteDone = 101.cint

proc sqlite3_open_v2(filename: cstring, db: ptr pointer, flags: cint,
  vfs: cstring): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_close_v2(db: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_errmsg(db: pointer): cstring {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_busy_timeout(db: pointer, milliseconds: cint): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_exec(db: pointer, sql: cstring, callback: pointer, arg: pointer,
  err: ptr cstring): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_free(memory: pointer) {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_prepare_v2(db: pointer, sql: cstring, n: cint, stmt: ptr pointer,
  tail: ptr cstring): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_step(stmt: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_finalize(stmt: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_bind_int64(stmt: pointer, i: cint, value: int64): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_bind_text(stmt: pointer, i: cint, value: cstring, n: cint,
  destructor: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_bind_double(stmt: pointer, i: cint, value: float64): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_bind_null(stmt: pointer, i: cint): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_column_count(stmt: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_column_text(stmt: pointer, i: cint): cstring {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_column_bytes(stmt: pointer, i: cint): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_changes(db: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_last_insert_rowid(db: pointer): int64 {.stdcall, dynlib: SqliteLib, importc.}

func dbv*(value: int): DbVal = DbVal(kind: dvInt, i: value.int64)
func dbv*(value: int64): DbVal = DbVal(kind: dvInt, i: value)
func dbv*(value: bool): DbVal = DbVal(kind: dvInt, i: ord(value).int64)
func dbv*(value: float): DbVal = DbVal(kind: dvReal, r: value)
func dbv*(value: float32): DbVal = DbVal(kind: dvReal, r: value.float64)
func dbv*(value: string): DbVal = DbVal(kind: dvText, s: value)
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
  for idx, arg in args:
    let col = (idx + 1).cint
    let resultCode =
      case arg.kind
      of dvNull: sqlite3_bind_null(stmt, col)
      of dvInt: sqlite3_bind_int64(stmt, col, arg.i)
      of dvReal: sqlite3_bind_double(stmt, col, arg.r)
      of dvText:  # SQLITE_TRANSIENT: SQLite copies the text
        sqlite3_bind_text(stmt, col, cstring(arg.s), arg.s.len.cint, cast[pointer](-1))
    if resultCode != SqliteOk: db.fail("bind")
  while true:
    let resultCode = sqlite3_step(stmt)
    if resultCode == SqliteDone: break
    if resultCode != SqliteRow: db.fail("step")
    if collect:
      var row = newSeq[string](sqlite3_column_count(stmt))
      for column in 0 ..< row.len:
        let text = sqlite3_column_text(stmt, column.cint)
        let n = sqlite3_column_bytes(stmt, column.cint)
        if text.isNil or n <= 0: continue
        row[column] = newString(n)            # explicit length: keeps text with embedded NULs intact
        copyMem(addr row[column][0], text, n)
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
