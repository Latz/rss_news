## Read-only access to the generic feeds.db the daemon fills for programs other than EchoChamber
## (table `articles`, see feeddaemon/Windows/README.md). Uses winsqlite3.dll, which ships with Windows 10+,
## so a program that has no SQLite of its own gains no dependency. A missing DLL, file or table reads as "no articles".
import std/dynlib

type
  DbArticle* = object
    rowid*: int64
    feedUrl*, feedTitle*, title*, url*, guid*, summary*, content*, imageUrl*: string
    author*: string   ## the feed's byline, "" if none (or from a daemon that does not keep it yet)
    publishedAt*, fetchedAt*: int64

  PDb = pointer
  PStmt = pointer

  Api = object
    openV2: proc(file: cstring, db: ptr PDb, flags: cint, vfs: cstring): cint {.cdecl, gcsafe.}
    close: proc(db: PDb): cint {.cdecl, gcsafe.}
    busyTimeout: proc(db: PDb, ms: cint): cint {.cdecl, gcsafe.}
    prepare: proc(db: PDb, sql: cstring, n: cint, st: ptr PStmt, tail: pointer): cint {.cdecl, gcsafe.}
    step: proc(st: PStmt): cint {.cdecl, gcsafe.}
    finalize: proc(st: PStmt): cint {.cdecl, gcsafe.}
    bindInt64: proc(st: PStmt, i: cint, v: int64): cint {.cdecl, gcsafe.}
    colText: proc(st: PStmt, i: cint): cstring {.cdecl, gcsafe.}
    colBytes: proc(st: PStmt, i: cint): cint {.cdecl, gcsafe.}
    colInt64: proc(st: PStmt, i: cint): int64 {.cdecl, gcsafe.}

const
  SqliteOk = 0.cint
  SqliteRow = 100.cint
  OpenReadOnly = 1.cint

proc loadApi(): (bool, Api) =
  let lib = loadLib("winsqlite3.dll")
  if lib == nil: return
  var a: Api
  template sym(field: untyped, name: string) =
    let p = lib.symAddr(name)
    if p == nil: return
    a.field = cast[typeof(a.field)](p)
  sym(openV2, "sqlite3_open_v2"); sym(close, "sqlite3_close"); sym(busyTimeout, "sqlite3_busy_timeout")
  sym(prepare, "sqlite3_prepare_v2"); sym(step, "sqlite3_step"); sym(finalize, "sqlite3_finalize")
  sym(bindInt64, "sqlite3_bind_int64"); sym(colText, "sqlite3_column_text")
  sym(colBytes, "sqlite3_column_bytes"); sym(colInt64, "sqlite3_column_int64")
  (true, a)

proc text(a: Api, st: PStmt, i: int): string =
  let p = a.colText(st, cint(i))
  if p == nil: return ""
  let n = int(a.colBytes(st, cint(i)))
  result = newString(n)
  if n > 0: copyMem(addr result[0], p, n)

proc readArticles*(dbPath: string, afterRowid: int64, limit = 5000): seq[DbArticle] =
  ## Rows with rowid > afterRowid, oldest first. Call from any thread; opens and closes the DB each time.
  let (ok, a) = loadApi()
  if not ok: return
  var db: PDb
  if a.openV2(dbPath.cstring, addr db, OpenReadOnly, nil) != SqliteOk:
    if db != nil: discard a.close(db)
    return
  defer: discard a.close(db)
  discard a.busyTimeout(db, 5000)
  var st: PStmt
  const Columns = "rowid,feed_url,feed_title,title,url,guid,summary,content,image_url,published_at,fetched_at"
  const Rest = " FROM articles WHERE rowid > ?1 ORDER BY rowid LIMIT ?2"
  var sql = "SELECT " & Columns & ",author" & Rest
  let hasAuthor = a.prepare(db, sql.cstring, cint(sql.len), addr st, nil) == SqliteOk
  if not hasAuthor:   # a feeds.db written by a daemon that does not keep bylines yet
    sql = "SELECT " & Columns & Rest
    if a.prepare(db, sql.cstring, cint(sql.len), addr st, nil) != SqliteOk: return   # no such table yet
  defer: discard a.finalize(st)
  discard a.bindInt64(st, 1, afterRowid)
  discard a.bindInt64(st, 2, int64(limit))
  while a.step(st) == SqliteRow:
    result.add DbArticle(rowid: a.colInt64(st, 0), feedUrl: a.text(st, 1), feedTitle: a.text(st, 2),
                         title: a.text(st, 3), url: a.text(st, 4), guid: a.text(st, 5), summary: a.text(st, 6),
                         content: a.text(st, 7), imageUrl: a.text(st, 8),
                         publishedAt: a.colInt64(st, 9), fetchedAt: a.colInt64(st, 10),
                         author: (if hasAuthor: a.text(st, 11) else: ""))
