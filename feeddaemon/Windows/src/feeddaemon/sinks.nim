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
    author TEXT,
    thumb_url TEXT,
    categories TEXT
);
CREATE INDEX IF NOT EXISTS idx_articles_published ON articles(published_at);
"""

proc hasColumn(db: PDb, table, column: string): bool =
  let statement = db.prepare("SELECT 1 FROM pragma_table_info('" & table & "') WHERE name='" & column & "'")
  defer: finalize(statement)
  statement.step()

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
    if not result.db.hasColumn("articles", "thumb_url"):   # ... and before thumbnail variants
      result.db.exec("ALTER TABLE articles ADD COLUMN thumb_url TEXT")
    if not result.db.hasColumn("articles", "categories"):   # ... and before the <category> list (one per line)
      result.db.exec("ALTER TABLE articles ADD COLUMN categories TEXT")
    result.insert = result.db.prepare(
      "INSERT OR IGNORE INTO articles (id,feed_url,feed_title,title,url,guid,summary,content,image_url," &
      "published_at,fetched_at,author,thumb_url,categories) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14)")
    let pruneStatement = result.db.prepare("DELETE FROM articles WHERE published_at < ?1")
    pruneStatement.bindInt(1, getTime().toUnix - PruneAfterDays * 86400)
    discard pruneStatement.step()
    finalize(pruneStatement)

proc close*(sink: var Sink) =
  case sink.kind
  of skMatrix: sink.matrix.close()
  of skGeneric:
    finalize(sink.insert)
    close(sink.db)

proc hostOfUrl(url: string): string =
  try:
    result = parseUri(url).hostname.toLowerAscii()
    if result.startsWith("www."): result = result[4 .. ^1]
  except CatchableError: discard

proc cutUtf8(text: string, maxBytes: int): string =
  if text.len <= maxBytes: return text
  var cut = maxBytes
  while cut > 0 and (ord(text[cut]) and 0xC0) == 0x80: dec cut
  text[0 ..< cut] & "…"

proc storeItem(sink: Sink, item: FeedItem, nowUnix: int64): bool =
  ## true if the article was new.
  let publishedUnix = item.publishedTime.toUnix
  let published = if publishedUnix > 0: min(publishedUnix, nowUnix) else: nowUnix
  case sink.kind
  of skMatrix:
    let score = scoreText(item.title, item.summary, item.body)
    let dot = Dot(id: articleId(item.link), title: item.title, url: item.link, domain: hostOfUrl(item.link),
                  teaser: cutUtf8(item.summary, 300), publishedAt: published, x: score.x, y: score.y)
    sink.matrix.insertArticle(dot, item.body, nowUnix)
  of skGeneric:
    let insertStatement = sink.insert
    reset(insertStatement)
    insertStatement.bindText(1, articleId(item.link)); insertStatement.bindText(2, item.feedUrl); insertStatement.bindText(3, item.feedTitle)
    insertStatement.bindText(4, item.title); insertStatement.bindText(5, item.link); insertStatement.bindText(6, item.guid)
    insertStatement.bindText(7, item.summary); insertStatement.bindText(8, item.body); insertStatement.bindText(9, item.imageUrl)
    insertStatement.bindInt(10, published); insertStatement.bindInt(11, nowUnix); insertStatement.bindText(12, item.author)
    insertStatement.bindText(13, item.thumbUrl); insertStatement.bindText(14, item.categories.join("\n"))
    discard insertStatement.step()
    sink.db.changes() > 0

proc ingestItems*(sink: Sink, items: seq[FeedItem]): int =
  ## Copies a delivery batch into the app's database in one transaction; returns how many were new
  ## to it (the app's own UNIQUE url ignores repeats).
  let nowUnix = getTime().toUnix
  case sink.kind
  of skMatrix: sink.matrix.beginTx()
  of skGeneric: sink.db.exec("BEGIN")
  for item in items:
    if item.link.len == 0 or item.title.len == 0: continue
    if sink.storeItem(item, nowUnix): inc result
  # on an exception the transaction is never committed; closing the connection rolls it back
  case sink.kind
  of skMatrix: sink.matrix.commitTx()
  of skGeneric: sink.db.exec("COMMIT")
