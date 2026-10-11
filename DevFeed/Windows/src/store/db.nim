## Persistence: feeds, articles (+ FTS5 index) and UI state in SQLite.
## In-memory `Article`s carry metadata only; bodies are read on demand.
import std/[os, tables, strutils]
import sqlite3, ../model/types, ../net/feedparse

type
  Db* = object
    h: Sqlite

  FeedRow* = object
    url*, fileName*, kind*, folder*, etag*, lastMod*: string
    lastFetch*: int64

proc defaultDbPath*(): string =
  let override = getEnv("DEVFEED_DB")
  if override.len > 0: return override
  let dir = getEnv("APPDATA", getHomeDir()) / "DevFeed"
  createDir(dir)
  dir / "devfeed.db"

proc openDb*(path: string): Db =
  var h: Sqlite
  check(h, sqlite3_open_v2(path.cstring, addr h,
    SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or SQLITE_OPEN_NOMUTEX, nil))
  result.h = h
  discard sqlite3_busy_timeout(h, 3000)
  h.exec "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA cache_size=-1024; PRAGMA mmap_size=0;"
  h.exec """
CREATE TABLE IF NOT EXISTS feeds(
  url TEXT PRIMARY KEY, file_name TEXT NOT NULL, kind TEXT NOT NULL DEFAULT 'rss',
  folder TEXT NOT NULL DEFAULT '', etag TEXT NOT NULL DEFAULT '',
  last_modified TEXT NOT NULL DEFAULT '', last_fetch INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS articles(
  rid INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE, guid TEXT NOT NULL,
  feed_url TEXT NOT NULL, title TEXT NOT NULL, teaser TEXT NOT NULL DEFAULT '',
  content TEXT NOT NULL DEFAULT '', url TEXT NOT NULL DEFAULT '', author TEXT NOT NULL DEFAULT '',
  published INTEGER NOT NULL DEFAULT 0, category TEXT NOT NULL DEFAULT '',
  read INTEGER NOT NULL DEFAULT 0, bookmarked INTEGER NOT NULL DEFAULT 0,
  item_type INTEGER NOT NULL DEFAULT 0, UNIQUE(feed_url, guid));
CREATE INDEX IF NOT EXISTS articles_feed ON articles(feed_url, published DESC);
CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE VIRTUAL TABLE IF NOT EXISTS art_fts USING fts5(
  title, content, content='articles', content_rowid='rid', tokenize='unicode61 remove_diacritics 2');
CREATE TRIGGER IF NOT EXISTS art_ai AFTER INSERT ON articles BEGIN
  INSERT INTO art_fts(rowid, title, content) VALUES (new.rid, new.title, new.content); END;
CREATE TRIGGER IF NOT EXISTS art_ad AFTER DELETE ON articles BEGIN
  INSERT INTO art_fts(art_fts, rowid, title, content) VALUES('delete', old.rid, old.title, old.content); END;
"""

proc close*(db: Db) = discard sqlite3_close(db.h)

# ------------------------------------------------------------------- feeds ---

proc loadFeeds*(db: Db): seq[FeedRow] =
  let s = db.h.prepare("SELECT url,file_name,kind,folder,etag,last_modified,last_fetch FROM feeds ORDER BY folder,file_name")
  defer: discard sqlite3_finalize(s)
  while sqlite3_step(s) == SQLITE_ROW:
    result.add FeedRow(url: s.colText(0), fileName: s.colText(1), kind: s.colText(2),
      folder: s.colText(3), etag: s.colText(4), lastMod: s.colText(5), lastFetch: s.colInt(6))

proc addFeed*(db: Db, url, fileName, kind, folder: string) =
  let s = db.h.prepare("INSERT OR IGNORE INTO feeds(url,file_name,kind,folder) VALUES(?,?,?,?)")
  defer: discard sqlite3_finalize(s)
  s.bindText(1, url); s.bindText(2, fileName); s.bindText(3, kind); s.bindText(4, folder)
  check(db.h, sqlite3_step(s))

proc setFeedCache*(db: Db, url, etag, lastMod: string, fetchedAt: int64, kind = "") =
  let s = db.h.prepare("UPDATE feeds SET etag=?, last_modified=?, last_fetch=?, kind=CASE WHEN ?<>'' THEN ? ELSE kind END WHERE url=?")
  defer: discard sqlite3_finalize(s)
  s.bindText(1, etag); s.bindText(2, lastMod); s.bindInt(3, fetchedAt)
  s.bindText(4, kind); s.bindText(5, kind); s.bindText(6, url)
  check(db.h, sqlite3_step(s))

proc countFeeds*(db: Db): int =
  let s = db.h.prepare("SELECT count(*) FROM feeds")
  defer: discard sqlite3_finalize(s)
  if sqlite3_step(s) == SQLITE_ROW: result = int(s.colInt(0))

# ---------------------------------------------------------------- articles ---

proc loadArticles*(db: Db, into: var Table[string, Article], feeds: Table[string, Feed]) =
  let s = db.h.prepare("SELECT id,feed_url,title,url,author,published,category,read,bookmarked,item_type FROM articles")
  defer: discard sqlite3_finalize(s)
  while sqlite3_step(s) == SQLITE_ROW:
    let feedUrl = s.colText(1)
    let id = s.colText(0)
    into[id] = Article(id: id, feedUrl: feedUrl, title: s.colText(2), url: s.colText(3),
      author: s.colText(4), publishedAt: s.colInt(5), category: s.colText(6),
      readStatus: s.colInt(7) != 0, bookmarked: s.colInt(8) != 0,
      itemType: FeedItemType(s.colInt(9)),
      publisher: (if feedUrl in feeds: feeds[feedUrl].fileName else: ""))

proc articleContent*(db: Db, id: string): string =
  let s = db.h.prepare("SELECT content FROM articles WHERE id=?")
  defer: discard sqlite3_finalize(s)
  s.bindText(1, id)
  if sqlite3_step(s) == SQLITE_ROW: result = s.colText(0)

proc idExists(db: Db, id: string): bool =
  let s = db.h.prepare("SELECT 1 FROM articles WHERE id=?")
  defer: discard sqlite3_finalize(s)
  s.bindText(1, id)
  sqlite3_step(s) == SQLITE_ROW

proc guidExists(db: Db, feedUrl, guid: string): bool =
  let s = db.h.prepare("SELECT 1 FROM articles WHERE feed_url=? AND guid=?")
  defer: discard sqlite3_finalize(s)
  s.bindText(1, feedUrl); s.bindText(2, guid)
  sqlite3_step(s) == SQLITE_ROW

proc storeItems*(db: Db, feed: Feed, items: seq[ParsedItem]): seq[Article] =
  ## Inserts unseen items in one transaction; returns metadata of the new ones.
  db.h.exec "BEGIN"
  try:
    let ins = db.h.prepare("INSERT INTO articles(id,guid,feed_url,title,teaser,content,url,author,published,category,item_type) VALUES(?,?,?,?,?,?,?,?,?,?,?)")
    defer: discard sqlite3_finalize(ins)
    for it in items:
      if db.guidExists(feed.url, it.guid): continue
      var id = fnv7(feed.url & "\0" & it.guid)
      var salt = 0
      while db.idExists(id):               # 28-bit hash: resolve collisions
        inc salt
        id = fnv7(feed.url & "\0" & it.guid & "#" & $salt)
      discard sqlite3_reset(ins)
      ins.bindText(1, id); ins.bindText(2, it.guid); ins.bindText(3, feed.url)
      ins.bindText(4, it.title); ins.bindText(5, it.teaser); ins.bindText(6, it.content)
      ins.bindText(7, it.link); ins.bindText(8, it.author)
      let pub = if it.published > 0: it.published else: 0'i64
      ins.bindInt(9, pub); ins.bindText(10, it.category); ins.bindInt(11, int64(ord(it.itemType)))
      check(db.h, sqlite3_step(ins))
      result.add Article(id: id, feedUrl: feed.url, title: it.title, url: it.link,
        author: it.author, publishedAt: pub, category: it.category,
        itemType: it.itemType, publisher: feed.fileName)
    db.h.exec "COMMIT"
  except CatchableError:
    db.h.exec "ROLLBACK"
    raise

proc setFlag(db: Db, column, id: string, v: bool) =
  let s = db.h.prepare("UPDATE articles SET " & column & "=? WHERE id=?")
  defer: discard sqlite3_finalize(s)
  s.bindInt(1, if v: 1 else: 0); s.bindText(2, id)
  check(db.h, sqlite3_step(s))

proc setRead*(db: Db, id: string, v: bool) = db.setFlag("read", id, v)
proc setBookmarked*(db: Db, id: string, v: bool) = db.setFlag("bookmarked", id, v)

# ---------------------------------------------------------------------- kv ---

proc kvGet*(db: Db, key: string, default = ""): string =
  let s = db.h.prepare("SELECT value FROM kv WHERE key=?")
  defer: discard sqlite3_finalize(s)
  s.bindText(1, key)
  if sqlite3_step(s) == SQLITE_ROW: s.colText(0) else: default

proc kvSet*(db: Db, key, value: string) =
  let s = db.h.prepare("INSERT INTO kv(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value")
  defer: discard sqlite3_finalize(s)
  s.bindText(1, key); s.bindText(2, value)
  check(db.h, sqlite3_step(s))
