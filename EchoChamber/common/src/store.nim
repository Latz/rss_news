## SQLite persistence (schema from the spec). Owned by the ingest thread; the UI never touches it.
import std/[os, strutils]
import ./model
import sqlite   # platform file: vendored amalgamation (Windows) / libsqlite3.so.0 (Linux)

const Schema = """
CREATE TABLE IF NOT EXISTS articles (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    teaser TEXT,
    content_clean TEXT,
    url TEXT UNIQUE NOT NULL,
    publisher_domain TEXT NOT NULL,
    published_at INTEGER NOT NULL,
    category TEXT,
    pos_x REAL NOT NULL,
    pos_y REAL NOT NULL,
    read_status INTEGER DEFAULT 0,
    bookmarked INTEGER DEFAULT 0,
    created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS topic_clusters (
    id TEXT PRIMARY KEY,
    topic_name TEXT NOT NULL,
    center_x REAL NOT NULL,
    center_y REAL NOT NULL,
    updated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS article_clusters (
    article_id TEXT REFERENCES articles(id) ON DELETE CASCADE,
    cluster_id TEXT REFERENCES topic_clusters(id) ON DELETE CASCADE,
    PRIMARY KEY (article_id, cluster_id)
);
CREATE INDEX IF NOT EXISTS idx_articles_coords ON articles(pos_x, pos_y);
CREATE INDEX IF NOT EXISTS idx_articles_published ON articles(published_at);
CREATE TABLE IF NOT EXISTS reading_log (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    article_id TEXT NOT NULL UNIQUE,
    domain TEXT NOT NULL,
    pos_x REAL NOT NULL,
    pos_y REAL NOT NULL,
    read_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_reading_log_time ON reading_log(read_at);
"""

type Store* = object
  db: PDb
  insertStmt, markReadStmt, bookmarkStmt, loadStmt: PStmt

proc articleId*(url: string): string =
  ## Stable 64-bit FNV-1a of the url as 16 hex digits.
  var h = 0xcbf29ce484222325'u64
  for c in url:
    h = (h xor uint64(ord(c))) * 0x100000001b3'u64
  toHex(h, 16).toLowerAscii

proc openStore*(path: string): Store =
  if path != ":memory:": createDir(path.parentDir)
  result.db = openDb(path)
  result.db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")
  result.db.exec(Schema)
  result.insertStmt = result.db.prepare(
    "INSERT OR IGNORE INTO articles (id,title,teaser,content_clean,url,publisher_domain,published_at,category," &
    "pos_x,pos_y,created_at) VALUES (?1,?2,?3,?4,?5,?6,?7,NULL,?8,?9,?10)")
  result.markReadStmt = result.db.prepare("UPDATE articles SET read_status=?2 WHERE id=?1")
  result.bookmarkStmt = result.db.prepare("UPDATE articles SET bookmarked=?2 WHERE id=?1")
  result.loadStmt = result.db.prepare(
    "SELECT id,title,url,publisher_domain,COALESCE(teaser,''),published_at,pos_x,pos_y,read_status,bookmarked " &
    "FROM articles WHERE published_at >= ?1 ORDER BY published_at DESC LIMIT ?2")

proc close*(s: var Store) =
  for st in [s.insertStmt, s.markReadStmt, s.bookmarkStmt, s.loadStmt]: finalize(st)
  close(s.db)

proc insertArticle*(s: Store, p: Dot, content: string, now: int64): bool =
  ## true if the article was new (url is UNIQUE; known urls are ignored).
  let st = s.insertStmt
  reset(st)
  st.bindText(1, p.id); st.bindText(2, p.title); st.bindText(3, p.teaser); st.bindText(4, content)
  st.bindText(5, p.url); st.bindText(6, p.domain); st.bindInt(7, p.publishedAt)
  st.bindFloat(8, p.x); st.bindFloat(9, p.y); st.bindInt(10, now)
  discard st.step()
  s.db.changes() > 0

proc beginTx*(s: Store) = s.db.exec("BEGIN")
proc commitTx*(s: Store) = s.db.exec("COMMIT")

proc setRead*(s: Store, id: string, v: bool) =
  reset(s.markReadStmt); s.markReadStmt.bindText(1, id); s.markReadStmt.bindInt(2, int64(v))
  discard s.markReadStmt.step()

proc setBookmark*(s: Store, id: string, v: bool) =
  reset(s.bookmarkStmt); s.bookmarkStmt.bindText(1, id); s.bookmarkStmt.bindInt(2, int64(v))
  discard s.bookmarkStmt.step()

proc loadPoints*(s: Store, since: int64, limit = 10_000): seq[Dot] =
  let st = s.loadStmt
  reset(st); st.bindInt(1, since); st.bindInt(2, limit)
  while st.step():
    result.add Dot(id: st.colText(0), title: st.colText(1), url: st.colText(2), domain: st.colText(3),
      teaser: st.colText(4), publishedAt: st.colInt(5), x: float32(st.colFloat(6)), y: float32(st.colFloat(7)),
      read: st.colInt(8) != 0, bookmarked: st.colInt(9) != 0)

proc knownKeys*(s: Store, limit = 20_000): seq[string] =
  ## Article urls, for feedcore's "has this feed new items" backoff logic.
  let st = s.db.prepare("SELECT url FROM articles ORDER BY published_at DESC LIMIT ?1")
  st.bindInt(1, limit)
  while st.step(): result.add st.colText(0)
  finalize(st)

proc pruneOlderThan*(s: Store, cutoff: int64) =
  ## Keeps bookmarked articles forever.
  let st = s.db.prepare("DELETE FROM articles WHERE published_at < ?1 AND bookmarked = 0")
  st.bindInt(1, cutoff)
  discard st.step()
  finalize(st)

proc saveClusters*(s: Store, clusters: seq[ClusterInfo], now: int64) =
  ## Replaces the cluster tables with the current clustering (it is recomputed from scratch each cycle).
  s.beginTx()
  s.db.exec("DELETE FROM article_clusters; DELETE FROM topic_clusters;")
  let tc = s.db.prepare("INSERT INTO topic_clusters (id,topic_name,center_x,center_y,updated_at) VALUES (?1,?2,?3,?4,?5)")
  let ac = s.db.prepare("INSERT OR IGNORE INTO article_clusters (article_id,cluster_id) VALUES (?1,?2)")
  for c in clusters:
    reset(tc)
    tc.bindText(1, c.id); tc.bindText(2, c.name); tc.bindFloat(3, c.cx); tc.bindFloat(4, c.cy); tc.bindInt(5, now)
    discard tc.step()
    for m in c.memberIds:
      reset(ac); ac.bindText(1, m); ac.bindText(2, c.id)
      discard ac.step()
  finalize(tc); finalize(ac)
  s.commitTx()

proc logRead*(s: Store, id: string, now: int64) =
  ## Records the first time an article was read (position and publisher are copied, so the log
  ## survives pruning of the article).
  let st = s.db.prepare("INSERT OR IGNORE INTO reading_log (article_id,domain,pos_x,pos_y,read_at) " &
                        "SELECT id,publisher_domain,pos_x,pos_y,?2 FROM articles WHERE id=?1")
  st.bindText(1, id); st.bindInt(2, now)
  discard st.step()
  finalize(st)

proc loadReads*(s: Store, since: int64): seq[ReadRec] =
  let st = s.db.prepare("SELECT article_id,domain,pos_x,pos_y,read_at FROM reading_log WHERE read_at >= ?1 ORDER BY read_at")
  st.bindInt(1, since)
  while st.step():
    result.add ReadRec(id: st.colText(0), domain: st.colText(1), x: float32(st.colFloat(2)),
                       y: float32(st.colFloat(3)), readAt: st.colInt(4))
  finalize(st)
