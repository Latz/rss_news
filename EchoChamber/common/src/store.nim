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
  for clusterIndex in url:
    h = (h xor uint64(ord(clusterIndex))) * 0x100000001b3'u64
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

proc close*(store: var Store) =
  for statement in [store.insertStmt, store.markReadStmt, store.bookmarkStmt, store.loadStmt]: finalize(statement)
  close(store.db)

proc insertArticle*(store: Store, dot: Dot, content: string, now: int64): bool =
  ## true if the article was new (url is UNIQUE; known urls are ignored).
  let statement = store.insertStmt
  reset(statement)
  statement.bindText(1, dot.id); statement.bindText(2, dot.title); statement.bindText(3, dot.teaser); statement.bindText(4, content)
  statement.bindText(5, dot.url); statement.bindText(6, dot.domain); statement.bindInt(7, dot.publishedAt)
  statement.bindFloat(8, dot.x); statement.bindFloat(9, dot.y); statement.bindInt(10, now)
  discard statement.step()
  store.db.changes() > 0

proc beginTx*(store: Store) = store.db.exec("BEGIN")
proc commitTx*(store: Store) = store.db.exec("COMMIT")

proc setRead*(store: Store, id: string, value: bool) =
  reset(store.markReadStmt); store.markReadStmt.bindText(1, id); store.markReadStmt.bindInt(2, int64(value))
  discard store.markReadStmt.step()

proc setBookmark*(store: Store, id: string, value: bool) =
  reset(store.bookmarkStmt); store.bookmarkStmt.bindText(1, id); store.bookmarkStmt.bindInt(2, int64(value))
  discard store.bookmarkStmt.step()

proc loadPoints*(store: Store, since: int64, limit = 10_000): seq[Dot] =
  let statement = store.loadStmt
  reset(statement); statement.bindInt(1, since); statement.bindInt(2, limit)
  while statement.step():
    result.add Dot(id: statement.colText(0), title: statement.colText(1), url: statement.colText(2), domain: statement.colText(3),
      teaser: statement.colText(4), publishedAt: statement.colInt(5), x: float32(statement.colFloat(6)), y: float32(statement.colFloat(7)),
      read: statement.colInt(8) != 0, bookmarked: statement.colInt(9) != 0)

proc knownKeys*(store: Store, limit = 20_000): seq[string] =
  ## Article urls, for feedcore's "has this feed new items" backoff logic.
  let statement = store.db.prepare("SELECT url FROM articles ORDER BY published_at DESC LIMIT ?1")
  statement.bindInt(1, limit)
  while statement.step(): result.add statement.colText(0)
  finalize(statement)

proc pruneOlderThan*(store: Store, cutoff: int64) =
  ## Keeps bookmarked articles forever.
  let statement = store.db.prepare("DELETE FROM articles WHERE published_at < ?1 AND bookmarked = 0")
  statement.bindInt(1, cutoff)
  discard statement.step()
  finalize(statement)

proc saveClusters*(store: Store, clusters: seq[ClusterInfo], now: int64) =
  ## Replaces the cluster tables with the current clustering (it is recomputed from scratch each cycle).
  store.beginTx()
  store.db.exec("DELETE FROM article_clusters; DELETE FROM topic_clusters;")
  let topicCluster = store.db.prepare("INSERT INTO topic_clusters (id,topic_name,center_x,center_y,updated_at) VALUES (?1,?2,?3,?4,?5)")
  let articleCluster = store.db.prepare("INSERT OR IGNORE INTO article_clusters (article_id,cluster_id) VALUES (?1,?2)")
  for clusterIndex in clusters:
    reset(topicCluster)
    topicCluster.bindText(1, clusterIndex.id); topicCluster.bindText(2, clusterIndex.name); topicCluster.bindFloat(3, clusterIndex.cx); topicCluster.bindFloat(4, clusterIndex.cy); topicCluster.bindInt(5, now)
    discard topicCluster.step()
    for member in clusterIndex.memberIds:
      reset(articleCluster); articleCluster.bindText(1, member); articleCluster.bindText(2, clusterIndex.id)
      discard articleCluster.step()
  finalize(topicCluster); finalize(articleCluster)
  store.commitTx()

proc logRead*(store: Store, id: string, now: int64) =
  ## Records the first time an article was read (position and publisher are copied, so the log
  ## survives pruning of the article).
  let statement = store.db.prepare("INSERT OR IGNORE INTO reading_log (article_id,domain,pos_x,pos_y,read_at) " &
                        "SELECT id,publisher_domain,pos_x,pos_y,?2 FROM articles WHERE id=?1")
  statement.bindText(1, id); statement.bindInt(2, now)
  discard statement.step()
  finalize(statement)

proc loadReads*(store: Store, since: int64): seq[ReadRec] =
  let statement = store.db.prepare("SELECT article_id,domain,pos_x,pos_y,read_at FROM reading_log WHERE read_at >= ?1 ORDER BY read_at")
  statement.bindInt(1, since)
  while statement.step():
    result.add ReadRec(id: statement.colText(0), domain: statement.colText(1), x: float32(statement.colFloat(2)),
                       y: float32(statement.colFloat(3)), readAt: statement.colInt(4))
  finalize(statement)
