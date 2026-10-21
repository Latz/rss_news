## Delivery target: each app's own SQLite file in its work_dir (WAL, so the GUI reads
## while the daemon writes). Fed from the daemon's store (feedstore.nim), always under the app's identity.
##   app_id "echochamber" -> <work_dir>/matrix.db, EchoChamber's own schema and tone/fact scoring
##                           (store.nim/scoring.nim are imported from the app, not copied)
##   any other app_id     -> <work_dir>/feeds.db, a plain `articles` table (see GenericSchema)
import std/[uri, strutils, times, os]
import feedcore/types
import sqlite, store, scoring, model

const
  PruneAfterDays = 60
  GenericSchema = """
CREATE TABLE IF NOT EXISTS articles (
    id TEXT PRIMARY KEY,
    feed_url TEXT NOT NULL,
    feed_title TEXT,
    title TEXT NOT NULL,
    url TEXT UNIQUE NOT NULL,
    guid TEXT,
    summary TEXT,
    content TEXT,
    image_url TEXT,
    published_at INTEGER NOT NULL,
    fetched_at INTEGER NOT NULL,
    author TEXT
);
CREATE INDEX IF NOT EXISTS idx_articles_published ON articles(published_at);
"""

proc hasColumn(db: PDb, table, column: string): bool =
  let st = db.prepare("SELECT 1 FROM pragma_table_info('" & table & "') WHERE name='" & column & "'")
  defer: finalize(st)
  st.step()

type
  SinkKind = enum skMatrix, skGeneric
  Sink* = object
    kind: SinkKind
    matrix: Store
    db: PDb
    insert: PStmt

proc openSink*(appId, workDir: string): Sink =
  if appId == "echochamber":
    result = Sink(kind: skMatrix, matrix: openStore(workDir / "matrix.db"))
    result.matrix.pruneOlderThan(getTime().toUnix - PruneAfterDays * 86400)
  else:
    result = Sink(kind: skGeneric, db: openDb(workDir / "feeds.db"))
    result.db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
    result.db.exec(GenericSchema)
    if not result.db.hasColumn("articles", "author"):   # a feeds.db from before bylines were kept
      result.db.exec("ALTER TABLE articles ADD COLUMN author TEXT")
    result.insert = result.db.prepare(
      "INSERT OR IGNORE INTO articles (id,feed_url,feed_title,title,url,guid,summary,content,image_url," &
      "published_at,fetched_at,author) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12)")
    let st = result.db.prepare("DELETE FROM articles WHERE published_at < ?1")
    st.bindInt(1, getTime().toUnix - PruneAfterDays * 86400)
    discard st.step()
    finalize(st)

proc close*(s: var Sink) =
  case s.kind
  of skMatrix: s.matrix.close()
  of skGeneric:
    finalize(s.insert)
    close(s.db)

proc hostOfUrl(url: string): string =
  try:
    result = parseUri(url).hostname.toLowerAscii()
    if result.startsWith("www."): result = result[4 .. ^1]
  except CatchableError: discard

proc cutUtf8(s: string, n: int): string =
  if s.len <= n: return s
  var cut = n
  while cut > 0 and (ord(s[cut]) and 0xC0) == 0x80: dec cut
  s[0 ..< cut] & "…"

proc storeItem(s: Sink, item: FeedItem, now: int64): bool =
  ## true if the article was new.
  let ts = item.publishedTime.toUnix
  let published = if ts > 0: min(ts, now) else: now
  case s.kind
  of skMatrix:
    let sc = scoreText(item.title, item.summary, item.body)
    let p = Dot(id: articleId(item.link), title: item.title, url: item.link, domain: hostOfUrl(item.link),
                teaser: cutUtf8(item.summary, 300), publishedAt: published, x: sc.x, y: sc.y)
    s.matrix.insertArticle(p, item.body, now)
  of skGeneric:
    let st = s.insert
    reset(st)
    st.bindText(1, articleId(item.link)); st.bindText(2, item.feedUrl); st.bindText(3, item.feedTitle)
    st.bindText(4, item.title); st.bindText(5, item.link); st.bindText(6, item.guid)
    st.bindText(7, item.summary); st.bindText(8, item.body); st.bindText(9, item.imageUrl)
    st.bindInt(10, published); st.bindInt(11, now); st.bindText(12, item.author)
    discard st.step()
    s.db.changes() > 0

proc ingestItems*(s: Sink, items: seq[FeedItem]): int =
  ## Copies a delivery batch into the app's database in one transaction; returns how many were new
  ## to it (the app's own UNIQUE url ignores repeats).
  let now = getTime().toUnix
  case s.kind
  of skMatrix: s.matrix.beginTx()
  of skGeneric: s.db.exec("BEGIN")
  for item in items:
    if item.link.len == 0 or item.title.len == 0: continue
    if s.storeItem(item, now): inc result
  # on an exception the transaction is never committed; closing the connection rolls it back
  case s.kind
  of skMatrix: s.matrix.commitTx()
  of skGeneric: s.db.exec("COMMIT")
