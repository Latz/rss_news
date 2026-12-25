## Read-only access to the generic feeds.db the daemon fills for programs other than EchoChamber
## (table `articles`, see feeddaemon/Windows/README.md). Uses winsqlite3.dll, which ships with Windows 10+,
## so a program that has no SQLite of its own gains no dependency. A missing DLL, file or table reads as "no articles".
## Linux: the daemon has no feeds.db, every client pulls with `articles` (feedbackend.pullArticles), so this reads nothing.
import std/strutils
when defined(windows): import std/dynlib

proc linesOf*(text: string): seq[string] =
  ## A list column (one entry per line, "" = none).
  if text.len == 0: @[] else: text.split('\n')

type
  DbArticle* = object
    rowid*: int64
    feedUrl*, feedTitle*, title*, url*, guid*, summary*, content*, imageUrl*: string
    author*: string   ## the feed's byline, "" if none (or from a daemon that does not keep it yet)
    thumbUrl*: string ## a smaller variant of imageUrl for thumbnails, "" = use imageUrl (or an older daemon)
    categories*: seq[string]  ## the item's <category> list as the feed delivered it, @[] if none (or an older daemon)
    publishedAt*, fetchedAt*: int64


when defined(windows):
  type
    PDb = pointer
    PStmt = pointer

    Api = object
      openV2: proc(file: cstring, db: ptr PDb, flags: cint, vfs: cstring): cint {.cdecl, gcsafe.}
      close: proc(db: PDb): cint {.cdecl, gcsafe.}
      busyTimeout: proc(db: PDb, milliseconds: cint): cint {.cdecl, gcsafe.}
      prepare: proc(db: PDb, sql: cstring, sqlLength: cint, statement: ptr PStmt, tail: pointer): cint {.cdecl, gcsafe.}
      step: proc(statement: PStmt): cint {.cdecl, gcsafe.}
      finalize: proc(statement: PStmt): cint {.cdecl, gcsafe.}
      bindInt64: proc(statement: PStmt, columnIndex: cint, value: int64): cint {.cdecl, gcsafe.}
      colText: proc(statement: PStmt, columnIndex: cint): cstring {.cdecl, gcsafe.}
      colBytes: proc(statement: PStmt, columnIndex: cint): cint {.cdecl, gcsafe.}
      colInt64: proc(statement: PStmt, columnIndex: cint): int64 {.cdecl, gcsafe.}

  const
    SqliteOk = 0.cint
    SqliteRow = 100.cint
    OpenReadOnly = 1.cint

  proc loadApi(): (bool, Api) =
    let lib = loadLib("winsqlite3.dll")
    if lib == nil: return
    var api: Api
    template sym(field: untyped, name: string) =
      let symbolAddress = lib.symAddr(name)
      if symbolAddress == nil: return
      # nimqc:ignore(sink/cast) reason="symAddr returns an untyped address; signatures as in sqlite3.h"
      api.field = cast[typeof(api.field)](symbolAddress)
    sym(openV2, "sqlite3_open_v2"); sym(close, "sqlite3_close"); sym(busyTimeout, "sqlite3_busy_timeout")
    sym(prepare, "sqlite3_prepare_v2"); sym(step, "sqlite3_step"); sym(finalize, "sqlite3_finalize")
    sym(bindInt64, "sqlite3_bind_int64"); sym(colText, "sqlite3_column_text")
    sym(colBytes, "sqlite3_column_bytes"); sym(colInt64, "sqlite3_column_int64")
    (true, api)

  proc text(api: Api, statement: PStmt, columnIndex: int): string =
    let textPointer = api.colText(statement, cint(columnIndex))
    if textPointer == nil: return ""
    let byteCount = int(api.colBytes(statement, cint(columnIndex)))
    result = newString(byteCount)
    if byteCount > 0: copyMem(addr result[0], textPointer, byteCount)

  proc prepareArticles(api: Api, db: PDb, statement: var PStmt): int =
    ## Prepares the query of readArticles; returns how many of the newer columns the table has, -1: no such table yet.
    const Columns = "rowid,feed_url,feed_title,title,url,guid,summary,content,image_url,published_at,fetched_at"
    const Rest = " FROM articles WHERE rowid > ?1 ORDER BY rowid LIMIT ?2"
    # newer columns last: a feeds.db written by an older daemon lacks categories, then thumb_url, then author
    for i, columns in [",author,thumb_url,categories", ",author,thumb_url", ",author", ""]:
      let sql = "SELECT " & Columns & columns & Rest
      if api.prepare(db, sql.cstring, cint(sql.len), addr statement, nil) == SqliteOk: return 3 - i
    -1

  proc articleAt(api: Api, statement: PStmt, extra: int): DbArticle =
    DbArticle(rowid: api.colInt64(statement, 0), feedUrl: api.text(statement, 1), feedTitle: api.text(statement, 2),
              title: api.text(statement, 3), url: api.text(statement, 4), guid: api.text(statement, 5), summary: api.text(statement, 6),
              content: api.text(statement, 7), imageUrl: api.text(statement, 8),
              publishedAt: api.colInt64(statement, 9), fetchedAt: api.colInt64(statement, 10),
              author: (if extra >= 1: api.text(statement, 11) else: ""),
              thumbUrl: (if extra >= 2: api.text(statement, 12) else: ""),
              categories: (if extra >= 3: linesOf(api.text(statement, 13)) else: @[]))

  proc readArticles*(dbPath: string, afterRowid: int64, limit = 5000): seq[DbArticle] =
    ## Rows with rowid > afterRowid, oldest first. Call from any thread; opens and closes the DB each time.
    let (apiLoaded, api) = loadApi()
    if not apiLoaded: return
    var db: PDb
    if api.openV2(dbPath.cstring, addr db, OpenReadOnly, nil) != SqliteOk:
      if db != nil: discard api.close(db)
      return
    defer: discard api.close(db)
    discard api.busyTimeout(db, 5000)
    var statement: PStmt
    let extra = api.prepareArticles(db, statement)
    if extra < 0: return   # no such table yet
    defer: discard api.finalize(statement)
    discard api.bindInt64(statement, 1, afterRowid)
    discard api.bindInt64(statement, 2, int64(limit))
    while api.step(statement) == SqliteRow:
      result.add api.articleAt(statement, extra)
else:
  proc readArticles*(dbPath: string, afterRowid: int64, limit = 5000): seq[DbArticle] =
    ## Pull model: no local database, so never any rows.
    discard
