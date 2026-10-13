## SQLite persistence through the OS-provided library (winsqlite3.dll ships with Windows 10+, libsqlite3.so.0 is on
## every Linux desktop; loaded at run time, so neither the exe nor the build needs sqlite headers) + JSON config.
import std/[os, json, jsonutils, tables]
import types, platform

type Db = pointer

const lib = when defined(windows): "winsqlite3.dll" else: "libsqlite3.so.0"
proc sqlite3_open(f: cstring, db: ptr Db): cint {.cdecl, dynlib: lib, importc.}
proc sqlite3_exec(db: Db, sql: cstring, cb, arg: pointer, err: ptr cstring): cint {.cdecl, dynlib: lib, importc.}
proc sqlite3_prepare_v2(db: Db, sql: cstring, n: cint, st: ptr pointer, tail: pointer): cint {.cdecl, dynlib: lib, importc.}
proc sqlite3_step(st: pointer): cint {.cdecl, dynlib: lib, importc.}
proc sqlite3_reset(st: pointer): cint {.cdecl, dynlib: lib, importc.}
proc sqlite3_finalize(st: pointer): cint {.cdecl, dynlib: lib, importc.}
proc sqlite3_bind_text(st: pointer, i: cint, t: cstring, n: cint, d: pointer): cint {.cdecl, dynlib: lib, importc.}
proc sqlite3_bind_int64(st: pointer, i: cint, v: int64): cint {.cdecl, dynlib: lib, importc.}
proc sqlite3_column_text(st: pointer, i: cint): cstring {.cdecl, dynlib: lib, importc.}
proc sqlite3_column_int64(st: pointer, i: cint): int64 {.cdecl, dynlib: lib, importc.}

var db: Db

proc exec(sql: string) = discard sqlite3_exec(db, sql, nil, nil, nil)

proc bindText(st: pointer, i: int, s: string) =
  discard sqlite3_bind_text(st, cint(i), s.cstring, cint(s.len), cast[pointer](-1))  # SQLITE_TRANSIENT

proc openDb*() =
  if sqlite3_open((dataDir() / "newsriver.db").cstring, addr db) != 0: db = nil; return
  exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA cache_size=-1024;")
  exec("""CREATE TABLE IF NOT EXISTS articles(id TEXT PRIMARY KEY, feed TEXT, title TEXT, teaser TEXT,
          url TEXT, publisher TEXT, domain TEXT, image TEXT, published INTEGER, category TEXT,
          read INTEGER DEFAULT 0, bookmarked INTEGER DEFAULT 0);
          CREATE INDEX IF NOT EXISTS idx_pub ON articles(published DESC);""")

proc pruneDb*(keep: int) =
  ## index-assisted: drop everything older than the keep-th newest article (bookmarks survive)
  exec("DELETE FROM articles WHERE bookmarked=0 AND published < " &
       "(SELECT published FROM articles ORDER BY published DESC LIMIT 1 OFFSET " & $keep & ")")

proc loadArticles*(keep: int, into: var Table[string, Article]) =
  if db == nil: return
  var st: pointer
  if sqlite3_prepare_v2(db, ("SELECT id,feed,title,teaser,url,publisher,domain,image,published,category,read,bookmarked " &
      "FROM articles ORDER BY published DESC LIMIT " & $keep).cstring, -1, addr st, nil) != 0: return
  while sqlite3_step(st) == 100:
    var a: Article
    a.id = $sqlite3_column_text(st, 0)
    a.feedUrl = $sqlite3_column_text(st, 1)
    a.title = $sqlite3_column_text(st, 2)
    a.teaser = $sqlite3_column_text(st, 3)
    a.url = $sqlite3_column_text(st, 4)
    a.publisher = $sqlite3_column_text(st, 5)
    a.domain = $sqlite3_column_text(st, 6)
    a.imageUrl = $sqlite3_column_text(st, 7)
    a.publishedAt = sqlite3_column_int64(st, 8)
    a.category = $sqlite3_column_text(st, 9)
    a.readStatus = sqlite3_column_int64(st, 10) != 0
    a.bookmarked = sqlite3_column_int64(st, 11) != 0
    into[a.id] = a
  discard sqlite3_finalize(st)

proc saveArticles*(items: seq[Article]) =
  if db == nil or items.len == 0: return
  var st: pointer
  exec("BEGIN")
  if sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO articles(id,feed,title,teaser,url,publisher,domain,image,published,category) VALUES(?,?,?,?,?,?,?,?,?,?)",
      -1, addr st, nil) == 0:
    for a in items:
      bindText(st, 1, a.id); bindText(st, 2, a.feedUrl); bindText(st, 3, a.title)
      bindText(st, 4, a.teaser); bindText(st, 5, a.url); bindText(st, 6, a.publisher)
      bindText(st, 7, a.domain); bindText(st, 8, a.imageUrl)
      discard sqlite3_bind_int64(st, 9, a.publishedAt)
      bindText(st, 10, a.category)
      discard sqlite3_step(st)
      discard sqlite3_reset(st)
    discard sqlite3_finalize(st)
  exec("COMMIT")

proc saveFlags*(a: Article) =
  if db == nil: return
  var st: pointer
  if sqlite3_prepare_v2(db, "UPDATE articles SET read=?,bookmarked=? WHERE id=?", -1, addr st, nil) == 0:
    discard sqlite3_bind_int64(st, 1, int64(a.readStatus))
    discard sqlite3_bind_int64(st, 2, int64(a.bookmarked))
    bindText(st, 3, a.id)
    discard sqlite3_step(st)
    discard sqlite3_finalize(st)

type Config = object
  feeds: seq[FeedCfg]
  columns: seq[ColumnConfig]
  feedDaemon: string     ## "auto" (default) or "never": never look for the feeddaemon

var feedDaemonSetting* = "auto"

proc feedDaemonNever*(): bool = feedDaemonSetting == "never"

proc saveConfig*(st: NewsRiverState) =
  try:
    writeFile(dataDir() / "config.json",
              pretty(toJson(Config(feeds: st.feeds, columns: st.columns, feedDaemon: feedDaemonSetting))))
  except IOError, OSError: discard

proc loadConfig*(st: var NewsRiverState): bool =
  try:
    let c = jsonTo(parseFile(dataDir() / "config.json"), Config, Joptions(allowMissingKeys: true))
    if c.columns.len == 0: return false
    if c.feedDaemon.len > 0: feedDaemonSetting = c.feedDaemon
    st.feeds = c.feeds
    st.columns = c.columns
    true
  except CatchableError:
    false
