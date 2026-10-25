## The daemon's own durable store, ~/.local/share/feeddaemon/store.db: which feeds the apps want
## (subscriptions), what was fetched (articles), and how far each app has taken it (cursors).
##
## Unlike the Windows daemon this store is the system of record: articles are fetched once per URL,
## kept for `retention_days` (config.json, default 30, 0 = keep forever) and served to every
## subscriber through `articles` (pull by id cursor). `ack` only advances the app's read cursor;
## it never deletes anything. Local apps and remote clients both use the same cursors.
##
## Every proc runs under one lock on one connection that stays open: closing a WAL database after a
## write checkpoints and syncs it (~100x the cost of the write itself), and that happened once per
## ingest batch / status / cursor update. Idle cost is the open file handle and SQLite's small page cache.
import std/[json, sets, locks, times, os, tables]
import feedcore/[types, identity, atomicwrite]
import sqlite
import ./common

const
  MaxContentBytes = 64 * 1024
  OrphanGraceSec = 7 * 86400       # a feed nobody subscribes to keeps its articles this long
  DefaultRetentionDays = 30
  MaxRetentionDays* = 3650
  UnlimitedFetchAgeDays = 90       # how old a feed item may be to be fetched when retention is unlimited

  Schema = """
CREATE TABLE IF NOT EXISTS feeds (
    url TEXT PRIMARY KEY,
    last_fetch INTEGER NOT NULL DEFAULT 0,      -- 0 = due now
    orphan_since INTEGER NOT NULL DEFAULT 0     -- unix time the last subscriber left, 0 = subscribed
);
CREATE TABLE IF NOT EXISTS subscriptions (
    app_id TEXT NOT NULL,
    url TEXT NOT NULL,
    name TEXT NOT NULL DEFAULT '',
    interval_min INTEGER NOT NULL,
    PRIMARY KEY (app_id, url)
);
CREATE INDEX IF NOT EXISTS idx_subs_url ON subscriptions(url);
CREATE TABLE IF NOT EXISTS articles (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    url TEXT NOT NULL,
    feed_url TEXT NOT NULL,
    feed_title TEXT NOT NULL DEFAULT '',
    title TEXT NOT NULL,
    guid TEXT NOT NULL DEFAULT '',
    summary TEXT NOT NULL DEFAULT '',
    content TEXT NOT NULL DEFAULT '',
    image_url TEXT NOT NULL DEFAULT '',
    published_at INTEGER NOT NULL,
    fetched_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_articles_feed ON articles(feed_url, id);
CREATE INDEX IF NOT EXISTS idx_articles_fetched ON articles(fetched_at);
CREATE TABLE IF NOT EXISTS seen (
    feed_url TEXT NOT NULL,     -- '' = remembered before dedup was per feed: blocks the url in every feed until it expires
    url TEXT NOT NULL,
    seen_at INTEGER NOT NULL,
    ckey TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (feed_url, url)
);
CREATE INDEX IF NOT EXISTS idx_seen_at ON seen(seen_at);
CREATE TABLE IF NOT EXISTS cursors (
    app_id TEXT PRIMARY KEY,
    delivered_id INTEGER NOT NULL DEFAULT 0,
    acked_id INTEGER NOT NULL DEFAULT 0
);
"""

type
  SubSpec* = object
    url*, name*: string
    intervalMin*: int          ## 0 = the app's default interval

  DueFeed* = object
    url*: string
    intervalSec*: int
    forced*: bool              ## never fetched, or a refresh was requested: ignore feed backoff

  FetchStats* = object
    feedsOk*, feedsFailed*, fresh*: int
    firstError*: string
    freshByUrl*: Table[string, int]

  CursorInfo* = object
    delivered*, acked*, unacked*: int64

  SqlArg = object
    isText: bool
    text: string
    number: int64

var storeLock: Lock
storeLock.initLock()

# -- Tiny query helpers ----------------------------------------------------------

proc sqlArg(text: string): SqlArg = SqlArg(isText: true, text: text)
proc sqlArg(number: int): SqlArg = SqlArg(number: int64(number))
proc sqlArg(number: int64): SqlArg = SqlArg(number: number)

proc prep(db: PDb, sql: string, args: openArray[SqlArg]): PStmt =
  result = db.prepare(sql)
  for index, arg in args:
    if arg.isText: result.bindText(index + 1, arg.text) else: result.bindInt(index + 1, arg.number)

proc run(db: PDb, sql: string, args: varargs[SqlArg]): int =
  ## Executes one DML statement; returns the rows it changed.
  let statement = db.prep(sql, args)
  defer: finalize(statement)
  discard statement.step()
  db.changes()

proc runPrepared(db: PDb, statement: PStmt, args: varargs[SqlArg]): int =
  ## Like run, on a statement prepared once by the caller (bulk loops).
  statement.reset()
  for index, arg in args:
    if arg.isText: statement.bindText(index + 1, arg.text) else: statement.bindInt(index + 1, arg.number)
  discard statement.step()
  db.changes()

proc scalar(db: PDb, sql: string, args: varargs[SqlArg]): int64 =
  let statement = db.prep(sql, args)
  defer: finalize(statement)
  if statement.step(): result = statement.colInt(0)

template eachRow(db: PDb, sql: string, args: openArray[SqlArg], row, body: untyped) =
  let row = db.prep(sql, args)
  try:
    while row.step(): body
  finally:
    finalize(row)

var storeDb: PDb   # guarded by storeLock; opened on first use and kept for the life of the process

proc migrateSeenPerFeed(db: PDb) =
  ## Stores from before per-feed dedup: `seen` was keyed by the article url alone, so a second feed carrying the
  ## same articles (another url of the same site, subscribed by another app) never got any of them. Rows whose
  ## article is still stored take its feed; the others keep '' and go on blocking that url until they expire.
  if db.scalar("SELECT COUNT(*) FROM pragma_table_info('seen') WHERE name='feed_url'") > 0: return
  logLine("store.db: one-time rebuild of the dedup memory (per feed)")
  db.exec("BEGIN")
  try:
    db.exec("ALTER TABLE seen RENAME TO seen_old; DROP INDEX IF EXISTS idx_seen_at;")
    db.exec(Schema)   # the new seen table and its index; everything else exists already
    db.exec("INSERT INTO seen (feed_url,url,seen_at,ckey) SELECT COALESCE(a.feed_url,''), s.url, s.seen_at, s.ckey FROM seen_old s " &
            "LEFT JOIN (SELECT url, MIN(feed_url) AS feed_url FROM articles GROUP BY url) a ON a.url=s.url; " &
            "DROP TABLE seen_old;")
    db.exec("COMMIT")
  except CatchableError:
    db.exec("ROLLBACK")
    raise

proc prepareStore(db: PDb) =
  ## One-time setup of the connection and the file (journal mode and the schema persist in the file,
  ## synchronous is per connection).
  # auto_vacuum only takes effect on a new file; it lets prune() give disk space back
  db.exec("PRAGMA auto_vacuum=INCREMENTAL; PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
  if db.scalar("PRAGMA auto_vacuum") != 2:   # a store from before auto_vacuum: one VACUUM rebuilds it in that mode
    logLine("store.db: one-time VACUUM to enable incremental auto_vacuum")
    db.exec("VACUUM")
  db.exec(Schema)
  if db.scalar("SELECT COUNT(*) FROM pragma_table_info('seen') WHERE name='ckey'") == 0:
    db.exec("ALTER TABLE seen ADD COLUMN ckey TEXT NOT NULL DEFAULT ''") # filled as the feeds are fetched again
  migrateSeenPerFeed(db)

template withStore(db, body: untyped) =
  {.cast(gcsafe).}:
    withLock storeLock:
      if storeDb.isNil:
        createDir(dataDir())
        let opened = openDb(dataDir() / "store.db")
        try: prepareStore(opened)
        except CatchableError:
          close(opened)
          raise
        storeDb = opened
      let db = storeDb
      body

proc nowSec(): int64 = getTime().toUnix

proc cutUtf8(text: string, maxBytes: int): string =
  if text.len <= maxBytes: return text
  var cutPos = maxBytes
  while cutPos > 0 and (ord(text[cutPos]) and 0xC0) == 0x80: dec cutPos
  text[0 ..< cutPos]

proc retentionDays*(): int =
  result = DefaultRetentionDays
  try:
    let configJson = parseJson(readFile(dataDir() / "config.json"))
    if configJson.kind == JObject: result = clamp(configJson{"retention_days"}.getInt(result), 0, MaxRetentionDays)
  except CatchableError: discard

proc maxAgeSeconds*(days: int): int64 =
  ## Feed items older than this are not fetched (they would be pruned at once).
  int64(if days == 0: UnlimitedFetchAgeDays else: days) * 86400

proc maxAgeSeconds*(): int64 = maxAgeSeconds(retentionDays())

proc setRetentionDays*(days: int) =
  ## Writes retention_days into config.json (other keys are kept); raises IOError/OSError on failure.
  let configPath = dataDir() / "config.json"
  var config = newJObject()
  try:
    let existingConfig = parseJson(readFile(configPath))
    if existingConfig.kind == JObject: config = existingConfig
  except CatchableError: discard
  config["retention_days"] = %clamp(days, 0, MaxRetentionDays)
  writeFileAtomic(configPath, pretty(config))

# -- Subscriptions ---------------------------------------------------------------

proc addSubDb(db: PDb, appId: string, spec: SubSpec, defaultInterval: int): bool =
  ## true if the subscription is new.
  let intervalMinutes = if spec.intervalMin > 0: spec.intervalMin else: defaultInterval
  let alreadySubscribed = db.scalar("SELECT COUNT(*) FROM subscriptions WHERE app_id=?1 AND url=?2", sqlArg(appId), sqlArg(spec.url)) > 0
  discard db.run("INSERT OR IGNORE INTO feeds (url) VALUES (?1)", sqlArg(spec.url))
  discard db.run("UPDATE feeds SET orphan_since=0 WHERE url=?1", sqlArg(spec.url))
  discard db.run("INSERT OR REPLACE INTO subscriptions (app_id,url,name,interval_min) VALUES (?1,?2,?3,?4)",
                 sqlArg(appId), sqlArg(spec.url), sqlArg(spec.name), sqlArg(intervalMinutes))
  discard db.run("INSERT OR IGNORE INTO cursors (app_id) VALUES (?1)", sqlArg(appId))
  if not alreadySubscribed:
    # the feed may already hold articles from earlier fetches: rewind so the app receives that backlog
    # (re-delivery of anything else is harmless, the app's own database ignores duplicates)
    let oldestArticleId = db.scalar("SELECT COALESCE(MIN(id),0) FROM articles WHERE feed_url=?1", sqlArg(spec.url))
    if oldestArticleId > 0:
      discard db.run("UPDATE cursors SET delivered_id=MIN(delivered_id,?1), acked_id=MIN(acked_id,?1) WHERE app_id=?2",
                     sqlArg(oldestArticleId - 1), sqlArg(appId))
  not alreadySubscribed

proc removeSubDb(db: PDb, appId, url: string): bool =
  if db.run("DELETE FROM subscriptions WHERE app_id=?1 AND url=?2", sqlArg(appId), sqlArg(url)) == 0: return false
  if db.scalar("SELECT COUNT(*) FROM subscriptions WHERE url=?1", sqlArg(url)) == 0:
    discard db.run("UPDATE feeds SET orphan_since=?2 WHERE url=?1", sqlArg(url), sqlArg(nowSec()))
  true

proc storeEnsureApp*(appId: string) =
  withStore(db):
    discard db.run("INSERT OR IGNORE INTO cursors (app_id) VALUES (?1)", sqlArg(appId))

proc storeAddSub*(appId: string, spec: SubSpec, defaultInterval: int): bool =
  withStore(db):
    db.exec("BEGIN")
    result = addSubDb(db, appId, spec, defaultInterval)
    db.exec("COMMIT")

proc storeRemoveSub*(appId, url: string): bool =
  withStore(db):
    db.exec("BEGIN")
    result = removeSubDb(db, appId, url)
    db.exec("COMMIT")

proc storeSubCount*(appId: string): int =
  withStore(db):
    result = int(db.scalar("SELECT COUNT(*) FROM subscriptions WHERE app_id=?1", sqlArg(appId)))

proc storeSetSubs*(appId: string, specs: seq[SubSpec], defaultInterval: int): tuple[added, removed: int] =
  ## Makes the app's subscriptions exactly `specs`, in one transaction.
  withStore(db):
    db.exec("BEGIN")
    var subscribedUrls = initHashSet[string]()
    for spec in specs:
      subscribedUrls.incl spec.url
      if addSubDb(db, appId, spec, defaultInterval): inc result.added
    var existingUrls: seq[string]
    eachRow(db, "SELECT url FROM subscriptions WHERE app_id=?1", [sqlArg(appId)], row):
      existingUrls.add row.colText(0)
    for existingUrl in existingUrls:
      if existingUrl notin subscribedUrls and removeSubDb(db, appId, existingUrl): inc result.removed
    db.exec("COMMIT")

proc storeRemoveApp*(appId: string) =
  withStore(db):
    db.exec("BEGIN")
    var existingUrls: seq[string]
    eachRow(db, "SELECT url FROM subscriptions WHERE app_id=?1", [sqlArg(appId)], row):
      existingUrls.add row.colText(0)
    for existingUrl in existingUrls: discard removeSubDb(db, appId, existingUrl)
    discard db.run("DELETE FROM cursors WHERE app_id=?1", sqlArg(appId))
    db.exec("COMMIT")

proc storeListSubs*(appId: string): seq[tuple[url, name: string, intervalMin: int, lastFetch: int64, articles: int64]] =
  withStore(db):
    eachRow(db, "SELECT s.url, s.name, s.interval_min, f.last_fetch, " &
                "(SELECT COUNT(*) FROM articles x WHERE x.feed_url=s.url) " &
                "FROM subscriptions s JOIN feeds f ON f.url=s.url WHERE s.app_id=?1 ORDER BY s.url",
            [sqlArg(appId)], row):
      result.add (row.colText(0), row.colText(1), int(row.colInt(2)), row.colInt(3), row.colInt(4))

# -- Fetch side --------------------------------------------------------------------

proc storeDueFeeds*(): tuple[due: seq[DueFeed], nextMs: int64] =
  ## Feeds whose own interval (the smallest among their subscribers) has elapsed, and the milliseconds
  ## until the next one becomes due (-1 = no subscribed feed at all).
  result.nextMs = -1
  withStore(db):
    let now = nowSec()
    eachRow(db, "SELECT f.url, f.last_fetch, (SELECT MIN(s.interval_min) FROM subscriptions s WHERE s.url=f.url) AS iv " &
                "FROM feeds f WHERE iv IS NOT NULL", [], row):
      let lastFetch = row.colInt(1)
      let intervalSec = row.colInt(2) * 60
      let dueAtSec = lastFetch + intervalSec
      if lastFetch == 0 or dueAtSec <= now:
        result.due.add DueFeed(url: row.colText(0), intervalSec: int(intervalSec), forced: lastFetch == 0)
      else:
        let msUntilDue = (dueAtSec - now) * 1000
        if result.nextMs < 0 or msUntilDue < result.nextMs: result.nextMs = msUntilDue

proc storeForce*(appId: string): int =
  ## Makes the app's feeds (all feeds for "") due now, ignoring backoff; returns how many.
  withStore(db):
    result =
      if appId.len == 0: db.run("UPDATE feeds SET last_fetch=0 WHERE orphan_since=0")
      else: db.run("UPDATE feeds SET last_fetch=0 WHERE url IN (SELECT url FROM subscriptions WHERE app_id=?1)", sqlArg(appId))

proc storeForceUrls*(urls: seq[string]): int =
  ## Makes just these feeds due now (like storeForce, but by URL); returns how many exist.
  withStore(db):
    db.exec("BEGIN")
    let updateStatement = db.prepare("UPDATE feeds SET last_fetch=0 WHERE url=?1 AND orphan_since=0")
    try:
      for feedUrl in urls: result += db.runPrepared(updateStatement, sqlArg(feedUrl))
    finally:
      finalize(updateStatement)
    db.exec("COMMIT")

proc storeTouch*(urls: seq[string]) =
  ## Marks fetch attempts (also failed ones) so a broken feed is retried after its interval, not in a loop.
  withStore(db):
    db.exec("BEGIN")
    let updateStatement = db.prepare("UPDATE feeds SET last_fetch=?2 WHERE url=?1")
    try:
      let now = nowSec()
      for feedUrl in urls: discard db.runPrepared(updateStatement, sqlArg(feedUrl), sqlArg(now))
    finally:
      finalize(updateStatement)
    db.exec("COMMIT")

proc storeActiveUrls*(): seq[string] =
  withStore(db):
    eachRow(db, "SELECT url FROM feeds WHERE orphan_since=0", [], row): result.add row.colText(0)

proc storeKnownKeys*(): HashSet[string] =
  ## feedcore item keys (itemKey: feed#guid, else the link) of articles seen before; feedcore compares its
  ## own keys with these to decide "does this fetch bring anything new?" (drives the quiet-feed backoff).
  withStore(db):
    eachRow(db, "SELECT ckey FROM seen WHERE ckey != '' ORDER BY seen_at DESC LIMIT 50000", [], row): result.incl row.colText(0)

proc storeIngest*(results: seq[FeedResult]): FetchStats =
  withStore(db):
    let now = nowSec()
    db.exec("BEGIN")
    let touchStatement = db.prepare("UPDATE feeds SET last_fetch=?2 WHERE url=?1")
    # per feed: the same article in another feed (another url of the same site) is new there
    let addSeenStatement = db.prepare("INSERT OR IGNORE INTO seen (feed_url,url,seen_at,ckey) SELECT ?1,?2,?3,?4 " &
                             "WHERE NOT EXISTS (SELECT 1 FROM seen WHERE feed_url='' AND url=?2)")
    let fixKeyStatement = db.prepare("UPDATE seen SET ckey=?3 WHERE feed_url IN (?1,'') AND url=?2 AND ckey=''")
    let addArticleStatement = db.prepare("INSERT INTO articles (url,feed_url,feed_title,title,guid,summary,content,image_url," &
                                "published_at,fetched_at) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)")
    try:
      for feedResult in results:
        discard db.runPrepared(touchStatement, sqlArg(feedResult.url), sqlArg(now))
        if not feedResult.ok:
          inc result.feedsFailed
          if result.firstError.len == 0: result.firstError = feedResult.url & ": " & feedResult.error
          continue
        inc result.feedsOk
        for item in feedResult.items:
          if item.link.len == 0 or item.title.len == 0: continue
          # `seen` outlives the article, so an article deleted after its acks is not fetched back in
          let contentKey = itemKey(item)
          if db.runPrepared(addSeenStatement, sqlArg(feedResult.url), sqlArg(item.link), sqlArg(now), sqlArg(contentKey)) == 0:
            # already known; rows from before the ckey column get their key now
            discard db.runPrepared(fixKeyStatement, sqlArg(feedResult.url), sqlArg(item.link), sqlArg(contentKey))
            continue
          let publishedUnix = item.publishedTime.toUnix
          discard db.runPrepared(addArticleStatement,
                                 sqlArg(item.link), sqlArg(feedResult.url), sqlArg(item.feedTitle), sqlArg(item.title), sqlArg(item.guid), sqlArg(item.summary),
                                 sqlArg(cutUtf8(item.body, MaxContentBytes)), sqlArg(item.imageUrl),
                                 sqlArg(if publishedUnix > 0: min(publishedUnix, now) else: now), sqlArg(now))
          inc result.fresh
          inc result.freshByUrl.mgetOrPut(feedResult.url, 0)
    finally:
      for statement in [touchStatement, addSeenStatement, fixKeyStatement, addArticleStatement]: finalize(statement)
    db.exec("COMMIT")

proc merge*(total: var FetchStats, batchStats: FetchStats) =
  ## Adds the stats of one ingest batch to the cycle's totals.
  total.feedsOk += batchStats.feedsOk
  total.feedsFailed += batchStats.feedsFailed
  total.fresh += batchStats.fresh
  if total.firstError.len == 0: total.firstError = batchStats.firstError
  for url, newCount in batchStats.freshByUrl: total.freshByUrl[url] = total.freshByUrl.getOrDefault(url, 0) + newCount

proc storeMarkDelivered*(appId: string, id: int64) =
  withStore(db):
    discard db.run("UPDATE cursors SET delivered_id=MAX(delivered_id,?2) WHERE app_id=?1", sqlArg(appId), sqlArg(id))

proc storeCursor*(appId: string): CursorInfo =
  withStore(db):
    eachRow(db, "SELECT delivered_id, acked_id FROM cursors WHERE app_id=?1", [sqlArg(appId)], row):
      result.delivered = row.colInt(0)
      result.acked = row.colInt(1)
    result.unacked = db.scalar("SELECT COUNT(*) FROM articles WHERE id > ?2 AND " &
                               "feed_url IN (SELECT url FROM subscriptions WHERE app_id=?1)",
                               sqlArg(appId), sqlArg(result.acked))

proc storeAck*(appId: string, upTo: int64): CursorInfo =
  ## Raises the app's acked_id to `upTo`, but never past what was delivered and never backwards.
  withStore(db):
    discard db.run("UPDATE cursors SET acked_id=MAX(acked_id,MIN(?2,delivered_id)) WHERE app_id=?1",
                   sqlArg(appId), sqlArg(upTo))
    eachRow(db, "SELECT delivered_id, acked_id FROM cursors WHERE app_id=?1", [sqlArg(appId)], row):
      result.delivered = row.colInt(0)
      result.acked = row.colInt(1)

# -- Pull side (local and remote clients) ---------------------------------------------------

type Article* = object
  id*: int64
  item*: FeedItem

proc storeArticles*(appId: string, afterId: int64, limit: int): seq[Article] =
  ## Articles of the app's feeds with id > afterId, oldest first.
  ## The ids are picked and sorted first (covering idx_articles_feed), then the full rows are read by
  ## primary key: sorting the rows themselves put every content column through a temp B-tree (~5x slower).
  withStore(db):
    eachRow(db, "SELECT id,url,feed_url,feed_title,title,guid,summary,content,image_url,published_at FROM articles " &
                "WHERE id IN (SELECT id FROM articles WHERE id > ?2 AND " &
                "feed_url IN (SELECT url FROM subscriptions WHERE app_id=?1) ORDER BY id LIMIT ?3) ORDER BY id",
            [sqlArg(appId), sqlArg(afterId), sqlArg(limit)], row):
      result.add Article(id: row.colInt(0), item: FeedItem(link: row.colText(1), feedUrl: row.colText(2),
                         feedTitle: row.colText(3), title: row.colText(4), guid: row.colText(5),
                         summary: row.colText(6), body: row.colText(7), imageUrl: row.colText(8),
                         publishedTime: fromUnix(row.colInt(9))))

proc storeNewSince*(appId: string, afterId: int64): tuple[count, maxId: int64] =
  ## How many articles of the app's feeds are newer than `afterId`, and the newest id (push streams).
  withStore(db):
    eachRow(db, "SELECT COUNT(*), COALESCE(MAX(id),0) FROM articles WHERE id > ?2 AND " &
                "feed_url IN (SELECT url FROM subscriptions WHERE app_id=?1)", [sqlArg(appId), sqlArg(afterId)], row):
      result = (row.colInt(0), row.colInt(1))

# -- Retention ---------------------------------------------------------------------

proc storePrune*() =
  ## Deletes what outlived retention_days (unless unlimited) and the articles of feeds nobody has
  ## subscribed to for a week.
  withStore(db):
    let now = nowSec()
    db.exec("BEGIN")
    let cutoff = now - OrphanGraceSec
    let orphanArticlesDeleted = db.run("DELETE FROM articles WHERE feed_url IN " &
                         "(SELECT url FROM feeds WHERE orphan_since>0 AND orphan_since<?1)", sqlArg(cutoff))
    discard db.run("DELETE FROM feeds WHERE orphan_since>0 AND orphan_since<?1", sqlArg(cutoff))
    var expiredArticlesDeleted = 0
    let days = retentionDays()
    if days > 0:
      expiredArticlesDeleted = db.run("DELETE FROM articles WHERE fetched_at < ?1", sqlArg(now - int64(days) * 86400))
    # dedup memory must outlive the fetch age window, otherwise pruned items would be fetched back in
    discard db.run("DELETE FROM seen WHERE seen_at < ?1", sqlArg(now - maxAgeSeconds(days) - 30 * 86400))
    db.exec("COMMIT")
    if expiredArticlesDeleted > 0: logLine("retention: dropped " & $expiredArticlesDeleted & " article(s) older than " & $days & " day(s)")
    if expiredArticlesDeleted + orphanArticlesDeleted > 0:
      db.exec("PRAGMA incremental_vacuum;")
      db.exec("PRAGMA wal_checkpoint(TRUNCATE);")
