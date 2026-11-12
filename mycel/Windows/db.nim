## SQLite-Anbindung (System-DLL `winsqlite3.dll`) und Schema-Migrationen.
##
## Das Standardmodul `db_sqlite` gibt es seit Nim 2.0 nicht mehr in der Stdlib
## (es ist ins externe Paket `db_connector` gewandert). Statt einer zusaetzlichen
## Abhaengigkeit werden die wenigen benoetigten C-Funktionen direkt an die in
## Windows 10+ mitgelieferte `winsqlite3.dll` gebunden.
import std/[os, strutils]

type
  Db* = ref object
    ## Offene SQLite-Verbindung (pro Thread eine eigene Verbindung verwenden).
    h: pointer

  DbError* = object of CatchableError

  DbValKind = enum dvNull, dvInt, dvText
  DbVal* = object
    case kind: DbValKind
    of dvNull: discard
    of dvInt: i: int64
    of dvText: s: string

  Row* = seq[string]

const
  SqliteLib = when defined(windows): "winsqlite3.dll" else: "libsqlite3.so(|.0)"   # Linux: die System-Bibliothek
  SqliteOk = 0.cint
  SqliteRow = 100.cint
  SqliteDone = 101.cint
  SchemaVersionTable = "schema_version"

  Migrations*: array[2, string] = [
    """
    CREATE TABLE feeds (
      id INTEGER PRIMARY KEY,
      url TEXT NOT NULL UNIQUE,
      title TEXT,
      enabled INTEGER NOT NULL DEFAULT 1,
      last_fetch INTEGER,
      last_error TEXT
    );
    CREATE TABLE articles (
      id INTEGER PRIMARY KEY,
      feed_id INTEGER NOT NULL REFERENCES feeds(id) ON DELETE CASCADE,
      guid TEXT NOT NULL,
      title TEXT NOT NULL,
      link TEXT,
      summary TEXT,
      published INTEGER,
      fetched INTEGER,
      vector BLOB,
      UNIQUE (feed_id, guid)
    );
    CREATE INDEX articles_published ON articles(published);
    CREATE TABLE edges (
      a INTEGER NOT NULL,
      b INTEGER NOT NULL,
      kind TEXT NOT NULL,
      weight REAL NOT NULL,
      PRIMARY KEY (a, b, kind)
    );
    CREATE TABLE read_events (
      id INTEGER PRIMARY KEY,
      article_id INTEGER NOT NULL,
      ts INTEGER NOT NULL,
      seconds REAL NOT NULL DEFAULT 0
    );
    """,
    # Link-Index: derselbe Artikel aus zwei Feeds (Haupt- und Rubrik-Feed) wird erkannt
    "CREATE INDEX articles_link ON articles(link);"
  ]  ## Index i hebt das Schema auf Version i+1 an.

proc sqlite3_open_v2(filename: cstring, db: ptr pointer, flags: cint,
  vfs: cstring): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_close_v2(db: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_errmsg(db: pointer): cstring {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_busy_timeout(db: pointer, milliseconds: cint): cint
  {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_exec(db: pointer, sql: cstring, callback: pointer, arg: pointer,
  err: ptr cstring): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_free(memory: pointer) {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_prepare_v2(db: pointer, sql: cstring, n: cint, stmt: ptr pointer,
  tail: ptr cstring): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_step(stmt: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_finalize(stmt: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_bind_int64(stmt: pointer, i: cint, value: int64): cint
  {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_bind_text(stmt: pointer, i: cint, value: cstring, n: cint,
  destructor: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_bind_null(stmt: pointer, i: cint): cint
  {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_column_count(stmt: pointer): cint
  {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_column_text(stmt: pointer, i: cint): cstring
  {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_changes(db: pointer): cint {.stdcall, dynlib: SqliteLib, importc.}
proc sqlite3_last_insert_rowid(db: pointer): int64
  {.stdcall, dynlib: SqliteLib, importc.}

func dbv*(value: int): DbVal = DbVal(kind: dvInt, i: value.int64)
func dbv*(value: int64): DbVal = DbVal(kind: dvInt, i: value)
func dbv*(value: bool): DbVal = DbVal(kind: dvInt, i: ord(value).int64)
func dbv*(value: string): DbVal = DbVal(kind: dvText, s: value)
func dbvNull*(): DbVal = DbVal(kind: dvNull)

proc fail(db: Db, what: string) {.noreturn.} =
  raise newException(DbError, what & ": " & $sqlite3_errmsg(db.h))

proc openDb*(path: string): Db =
  ## Oeffnet (und erzeugt ggf.) die Datenbank `path`; ":memory:" ist erlaubt.
  if path != ":memory:":
    createDir(parentDir(path))
  result = Db()
  # READWRITE | CREATE | FULLMUTEX
  if sqlite3_open_v2(path, addr result.h, 0x2 or 0x4 or 0x10000, nil) != SqliteOk:
    let msg = if result.h.isNil: "Speicher" else: $sqlite3_errmsg(result.h)
    if not result.h.isNil: discard sqlite3_close_v2(result.h)
    raise newException(DbError, "Datenbank nicht zu oeffnen: " & msg)
  discard sqlite3_busy_timeout(result.h, 5000)
  discard sqlite3_exec(result.h, "PRAGMA foreign_keys=ON;", nil, nil, nil)

proc close*(db: Db) =
  ## Schliesst die Verbindung.
  if not db.h.isNil:
    discard sqlite3_close_v2(db.h)
    db.h = nil

proc execScript*(db: Db, sql: string) =
  ## Fuehrt ein oder mehrere SQL-Statements ohne Parameter aus.
  var err: cstring
  if sqlite3_exec(db.h, sql, nil, nil, addr err) != SqliteOk:
    let msg = $err
    sqlite3_free(err)
    raise newException(DbError, msg)

proc run(db: Db, sql: string, args: openArray[DbVal],
    rows: var seq[Row], collect: bool) =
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
      of dvText:  # SQLITE_TRANSIENT: SQLite kopiert den Text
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
        row[column] = if text.isNil: "" else: $text
      rows.add row

proc exec*(db: Db, sql: string, args: varargs[DbVal, dbv]) =
  ## Fuehrt ein Statement mit `?`-Parametern aus.
  var none: seq[Row]
  db.run(sql, args, none, false)

proc query*(db: Db, sql: string, args: varargs[DbVal, dbv]): seq[Row] =
  ## Fuehrt eine Abfrage aus; NULL wird zu "".
  db.run(sql, args, result, true)

proc scalarInt*(db: Db, sql: string, args: varargs[DbVal, dbv]): int64 =
  ## Liefert die erste Spalte der ersten Zeile als Zahl (0 bei leerem Ergebnis).
  let rows = db.query(sql, args)
  if rows.len > 0 and rows[0].len > 0 and rows[0][0].len > 0:
    result = parseBiggestInt(rows[0][0])

proc changes*(db: Db): int = sqlite3_changes(db.h).int
  ## Zeilen, die vom letzten Statement geaendert wurden.

proc lastInsertId*(db: Db): int64 = sqlite3_last_insert_rowid(db.h)

proc schemaVersion*(db: Db): int =
  ## Aktuelle Schema-Version (0 = leere Datenbank).
  db.execScript("CREATE TABLE IF NOT EXISTS " & SchemaVersionTable &
    " (version INTEGER NOT NULL);")
  int(db.scalarInt("SELECT MAX(version) FROM " & SchemaVersionTable))

proc migrate*(db: Db) =
  ## Bringt das Schema auf die neueste Version; jede Stufe in einer Transaktion.
  let current = db.schemaVersion()
  for value in current ..< Migrations.len:
    db.execScript("BEGIN;")
    try:
      db.execScript(Migrations[value])
      db.exec("INSERT INTO " & SchemaVersionTable & " (version) VALUES (?)", value + 1)
      db.execScript("COMMIT;")
    except DbError:
      db.execScript("ROLLBACK;")
      raise
