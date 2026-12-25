## What the Windows and the Linux feedstore.nim share, included (not imported) because it uses the withStore
## template, which needs the platform's dataDir() and logLine(): the schema, the one connection, retention_days,
## the fetch side (which feeds are due, ingest with per-feed dedup) and the per-app cursors. Together with
## storecore.nim (SQL helpers) and subscriptions.nim (the subscription queries).
##
## Lifetime of an article: it is fetched once per URL no matter how many apps subscribe and stays in the store
## for `retention_days` (config.json, default 30, 0 = keep forever; max 3650). `ack` only advances the app's
## cursor and never deletes anything. A feed nobody subscribes to keeps its articles 7 days. The `seen` list
## keeps deleted articles from being fetched back in.
##
## The including module imports std/[json, sets, locks, times, os, tables], feedcore/[types, identity,
## atomicwrite], sqlite, ./common and ../../../common/src/storecore. What differs per platform stays there:
## how articles reach the apps besides the `articles` pull (Windows: also a copy into the app's own database) and the
## storePrune wrapper.

const
  MaxContentBytes = 64 * 1024
  OrphanGraceSec = 7 * 86400       # a feed nobody subscribes to keeps its articles this long
  DefaultRetentionDays = 30
  MaxRetentionDays* = 3650
  UnlimitedFetchAgeDays = 90       # how old a feed item may be to be fetched when retention is unlimited
  PruneStepRows = 2000             # rows per prune step (one short transaction each)
  PruneStepPages = 256             # pages per incremental_vacuum step
  PruneBudgetMs = 5000             # one prune call works at most this long; the next one goes on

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
    max_interval_min INTEGER NOT NULL DEFAULT 0,   -- 0 = the default maximum backoff gap (1 day)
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
    fetched_at INTEGER NOT NULL,
    author TEXT NOT NULL DEFAULT '',
    thumb_url TEXT NOT NULL DEFAULT '',
    categories TEXT NOT NULL DEFAULT ''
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
  DueFeed* = object
    url*: string
    intervalSec*: int
    maxIntervalSec*: int       ## 0 = the default maximum backoff gap
    forced*: bool              ## never fetched, or a refresh was requested: ignore feed backoff

  FetchStats* = object
    feedsOk*, feedsFailed*, fresh*: int
    firstError*: string
    freshByUrl*: Table[string, int]

  CursorInfo* = object
    delivered*, acked*, unacked*: int64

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
  if db.scalar("SELECT COUNT(*) FROM pragma_table_info('articles') WHERE name='author'") == 0:
    db.exec("ALTER TABLE articles ADD COLUMN author TEXT NOT NULL DEFAULT ''")   # stores from before bylines were kept
  if db.scalar("SELECT COUNT(*) FROM pragma_table_info('articles') WHERE name='thumb_url'") == 0:
    db.exec("ALTER TABLE articles ADD COLUMN thumb_url TEXT NOT NULL DEFAULT ''")   # stores from before thumbnail variants
  if db.scalar("SELECT COUNT(*) FROM pragma_table_info('articles') WHERE name='categories'") == 0:
    db.exec("ALTER TABLE articles ADD COLUMN categories TEXT NOT NULL DEFAULT ''")   # the item's <category> list, one per line
  if db.scalar("SELECT COUNT(*) FROM pragma_table_info('seen') WHERE name='ckey'") == 0:
    db.exec("ALTER TABLE seen ADD COLUMN ckey TEXT NOT NULL DEFAULT ''") # filled as the feeds are fetched again
  if db.scalar("SELECT COUNT(*) FROM pragma_table_info('subscriptions') WHERE name='max_interval_min'") == 0:
    db.exec("ALTER TABLE subscriptions ADD COLUMN max_interval_min INTEGER NOT NULL DEFAULT 0")   # stores from before the client-chosen maximum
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
      try:
        body
      except CatchableError:
        # the one connection outlives every call: a half-done BEGIN would make every later BEGIN fail
        try: db.exec("ROLLBACK")
        except CatchableError: discard   # no transaction was open
        raise

proc retentionDays*(): int =
  result = DefaultRetentionDays
  try:
    let configJson = parseJson(readFile(dataDir() / "config.json"))
    if configJson.kind == JObject: result = clamp(configJson{"retention_days"}.getInt(result), 0, MaxRetentionDays)
  except CatchableError: discard

proc maxAgeSeconds*(days: int): int64 =
  ## Feed items older than this are not fetched (they would be pruned at once).
  int64(if days == 0: UnlimitedFetchAgeDays else: days) * 86400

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

include ./subscriptions

# -- Fetch side --------------------------------------------------------------------

proc storeDueFeeds*(): tuple[due: seq[DueFeed], nextMs: int64] =
  ## Feeds whose own interval (the smallest among their subscribers) has elapsed, and the milliseconds
  ## until the next one becomes due (-1 = no subscribed feed at all).
  result.nextMs = -1
  withStore(db):
    let now = nowSec()
    eachRow(db, "SELECT f.url, f.last_fetch, (SELECT MIN(s.interval_min) FROM subscriptions s WHERE s.url=f.url) AS iv, " &
                "(SELECT MIN(NULLIF(s.max_interval_min,0)) FROM subscriptions s WHERE s.url=f.url) AS mx " &
                "FROM feeds f WHERE iv IS NOT NULL", [], row):
      let lastFetch = row.colInt(1)
      let intervalSec = row.colInt(2) * 60
      let dueAtSec = lastFetch + intervalSec
      if lastFetch == 0 or dueAtSec <= now:
        result.due.add DueFeed(url: row.colText(0), intervalSec: int(intervalSec), maxIntervalSec: int(row.colInt(3)) * 60, forced: lastFetch == 0)
      else:
        let msUntilDue = (dueAtSec - now) * 1000
        if result.nextMs < 0 or msUntilDue < result.nextMs: result.nextMs = msUntilDue

proc storeForce*(appId: string): int =
  ## Makes the app's feeds (all feeds for "") due now, ignoring backoff; returns how many.
  withStore(db):
    result =
      if appId.len == 0: db.run("UPDATE feeds SET last_fetch=0 WHERE orphan_since=0")
      else: db.run("UPDATE feeds SET last_fetch=0 WHERE url IN (SELECT url FROM subscriptions WHERE app_id=?1)", sqlArg(appId))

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
                                "published_at,fetched_at,author,thumb_url,categories) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13)")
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
                                 sqlArg(if publishedUnix > 0: min(publishedUnix, now) else: now), sqlArg(now),
                                 sqlArg(item.author), sqlArg(item.thumbUrl), sqlArg(item.categories))
          inc result.fresh
          inc result.freshByUrl.mgetOrPut(feedResult.url, 0)
    finally:
      for statement in [touchStatement, addSeenStatement, fixKeyStatement, addArticleStatement]: finalize(statement)
    db.exec("COMMIT")

# -- Cursors -----------------------------------------------------------------------

proc merge*(total: var FetchStats, batchStats: FetchStats) =
  ## Adds the stats of one ingest batch to the cycle's totals.
  total.feedsOk += batchStats.feedsOk
  total.feedsFailed += batchStats.feedsFailed
  total.fresh += batchStats.fresh
  if total.firstError.len == 0: total.firstError = batchStats.firstError
  for url, newCount in batchStats.freshByUrl: total.freshByUrl[url] = total.freshByUrl.getOrDefault(url, 0) + newCount

proc feedLogLine*(feedResult: FeedResult, newCount: int): string =
  ## The log line of one fetched feed. "feed <url>: ..." is what the apps' log windows filter on.
  let state = feedResult.newState
  result = "feed " & feedResult.url & ": "
  if not feedResult.ok:
    result.add "FAILED: " & feedResult.error & " (http " & $state.lastStatus & ", errors in a row: " &
               $(state.consecutiveErrorCount + state.consecutive404Count) & ")"
    if state.disabled: result.add ", disabled after repeated 404"
    return
  let minutesUntilNextCheck = max(0, int((state.nextEligibleCheck - getTime()).inSeconds) div 60)
  result.add (if feedResult.notModified: "unchanged (304)" else: "ok, " & $newCount & " new") &
             ", next check in ~" & $minutesUntilNextCheck & " min (quiet polls: " & $state.consecutiveNoChangeCount & ")"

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

# -- Pull side (the `articles` action, both platforms) ---------------------------------------

type Article* = object
  id*: int64
  item*: FeedItem

proc storeArticles*(appId: string, afterId: int64, limit: int): seq[Article] =
  ## Articles of the app's feeds with id > afterId, oldest first.
  ## The ids are picked and sorted first (covering idx_articles_feed), then the full rows are read by
  ## primary key: sorting the rows themselves put every content column through a temp B-tree (~5x slower).
  withStore(db):
    eachRow(db, "SELECT id,url,feed_url,feed_title,title,guid,summary,content,image_url,published_at,author,thumb_url,categories FROM articles " &
                "WHERE id IN (SELECT id FROM articles WHERE id > ?2 AND " &
                "feed_url IN (SELECT url FROM subscriptions WHERE app_id=?1) ORDER BY id LIMIT ?3) ORDER BY id",
            [sqlArg(appId), sqlArg(afterId), sqlArg(limit)], row):
      result.add Article(id: row.colInt(0), item: FeedItem(link: row.colText(1), feedUrl: row.colText(2),
                         feedTitle: row.colText(3), title: row.colText(4), guid: row.colText(5),
                         summary: row.colText(6), body: row.colText(7), imageUrl: row.colText(8),
                         publishedTime: fromUnix(row.colInt(9)), author: row.colText(10), thumbUrl: row.colText(11),
                         categories: linesOf(row.colText(12))))

proc articleJson*(article: Article): JsonNode =
  ## An article as the `articles` action sends it (feeddaemon/API.md, "Article").
  %*{"id": article.id, "url": article.item.link, "feed_url": article.item.feedUrl, "feed_title": article.item.feedTitle,
     "title": article.item.title, "guid": article.item.guid, "summary": article.item.summary, "content": article.item.body,
     "image_url": article.item.imageUrl, "published_at": article.item.publishedTime.toUnix,
     "author": article.item.author, "thumb_url": article.item.thumbUrl, "categories": article.item.categories}

# -- Retention ---------------------------------------------------------------------

proc storePrune*(seenKeepSec: int64) =
  ## Deletes what outlived retention_days (unless unlimited) and the articles of feeds nobody has
  ## subscribed to for a week. `seenKeepSec`: how long the dedup memory is kept; it must outlive the age window in
  ## which feed items are still fetched, otherwise pruned items would be fetched back in.
  ## Works in short steps and lets go of the store lock between them, within PruneBudgetMs per call: one big
  ## DELETE + incremental_vacuum held the lock ~16 s on a 390 MB store (56k articles), and every client call waited
  ## (measured 2026-11-23). Each step commits on its own; what is left over is done by the next prune (hourly).
  let deadline = epochTime() + PruneBudgetMs / 1000
  proc deleteInSteps(sql: string, arg: int64): int =
    while epochTime() < deadline:
      var deleted = 0
      withStore(db): deleted = db.run(sql, sqlArg(arg))
      result += deleted
      if deleted < PruneStepRows: return
      sleep(2)   # the lock is not fair: give a waiting pipe worker the chance to get it
  let now = nowSec()
  let cutoff = now - OrphanGraceSec
  let orphanArticlesDeleted = deleteInSteps("DELETE FROM articles WHERE rowid IN (SELECT rowid FROM articles WHERE feed_url IN " &
                                            "(SELECT url FROM feeds WHERE orphan_since>0 AND orphan_since<?1) LIMIT " & $PruneStepRows & ")", cutoff)
  if epochTime() < deadline:   # only once their articles are all gone
    withStore(db): discard db.run("DELETE FROM feeds WHERE orphan_since>0 AND orphan_since<?1 AND " &
                                  "NOT EXISTS (SELECT 1 FROM articles WHERE feed_url=feeds.url)", sqlArg(cutoff))
  var expiredArticlesDeleted = 0
  let days = retentionDays()
  if days > 0:
    expiredArticlesDeleted = deleteInSteps("DELETE FROM articles WHERE rowid IN (SELECT rowid FROM articles WHERE fetched_at < ?1 LIMIT " &
                                           $PruneStepRows & ")", now - int64(days) * 86400)
  discard deleteInSteps("DELETE FROM seen WHERE rowid IN (SELECT rowid FROM seen WHERE seen_at < ?1 LIMIT " & $PruneStepRows & ")",
                        now - seenKeepSec)
  if expiredArticlesDeleted > 0: logLine("retention: dropped " & $expiredArticlesDeleted & " article(s) older than " & $days & " day(s)")
  # hand the freed pages back to the file system (also those a prune cut short left behind) and keep the WAL from lingering
  var vacuumed = false
  var lastFree = high(int64)
  while epochTime() < deadline:
    var freePages = 0'i64
    withStore(db):
      freePages = db.scalar("PRAGMA freelist_count")
      if freePages > 0 and freePages < lastFree:
        db.exec("PRAGMA incremental_vacuum(" & $PruneStepPages & ");")
        vacuumed = true
    if freePages == 0 or freePages >= lastFree: break   # done, or nothing moves (not in incremental mode)
    lastFree = freePages
    sleep(2)
  if vacuumed or expiredArticlesDeleted + orphanArticlesDeleted > 0:
    withStore(db): db.exec("PRAGMA wal_checkpoint(TRUNCATE);")
