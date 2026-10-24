## The daemon's own durable store, %ProgramData%\FeedDaemon\store.db: which feeds the apps want
## (subscriptions), what was fetched (articles), and how far each app has taken it (cursors).
## Fetching needs no user identity, so it keeps going while no app is running or logged in.
##
## Lifetime of an article: it is fetched once per URL no matter how many apps subscribe, copied
## into each subscriber's own database (delivery, see scheduler.nim), and deleted as soon as every
## current subscriber of its feed has `ack`ed it. `retention_days` (config.json, default 30, max 60)
## is the safety net for apps that never ack, so the file cannot grow without bound.
##
## Every proc runs under one lock on one connection that stays open: closing a WAL database after a
## write checkpoints and syncs it (measured: ~100x the cost of the write itself), and that happened
## once per ingest batch / ack / status. Idle cost is the open file handle and SQLite's small page cache.
import std/[json, sets, locks, times, os]
import feedcore/[types, identity, atomicwrite]
import sqlite
import ./common

const
  MaxContentBytes = 64 * 1024
  OrphanGraceSec = 7 * 86400       # a feed nobody subscribes to keeps its articles this long
  SeenKeepSec = 60 * 86400         # dedup memory; items older than any app's max age are never fetched again
  DefaultRetentionDays = 30
  MaxRetentionDays* = 60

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
    fetched_at INTEGER NOT NULL,
    author TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_articles_feed ON articles(feed_url, id);
CREATE INDEX IF NOT EXISTS idx_articles_fetched ON articles(fetched_at);
CREATE TABLE IF NOT EXISTS seen (
    feed_url TEXT NOT NULL,     -- '' = remembered before dedup was per feed: blocks the url in every feed until it expires
    url TEXT NOT NULL,
    seen_at INTEGER NOT NULL,
    ckey TEXT NOT NULL DEFAULT '',  -- feedcore's itemKey (feed#guid, else the link)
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

  CursorInfo* = object
    delivered*, acked*, unacked*: int64

  Arg = object
    isText: bool
    s: string
    i: int64

var storeLock: Lock
storeLock.initLock()

# -- Tiny query helpers ----------------------------------------------------------

proc a(s: string): Arg = Arg(isText: true, s: s)
proc a(i: int): Arg = Arg(i: int64(i))
proc a(i: int64): Arg = Arg(i: i)

proc prep(db: PDb, sql: string, args: openArray[Arg]): PStmt =
  result = db.prepare(sql)
  for n, v in args:
    if v.isText: result.bindText(n + 1, v.s) else: result.bindInt(n + 1, v.i)

proc run(db: PDb, sql: string, args: varargs[Arg]): int =
  ## Executes one DML statement; returns the rows it changed.
  let st = db.prep(sql, args)
  defer: finalize(st)
  discard st.step()
  db.changes()

proc runPrepared(db: PDb, st: PStmt, args: varargs[Arg]): int =
  ## Like run, on a statement prepared once by the caller (bulk loops).
  st.reset()
  for n, v in args:
    if v.isText: st.bindText(n + 1, v.s) else: st.bindInt(n + 1, v.i)
  discard st.step()
  db.changes()

proc scalar(db: PDb, sql: string, args: varargs[Arg]): int64 =
  let st = db.prep(sql, args)
  defer: finalize(st)
  if st.step(): result = st.colInt(0)

template eachRow(db: PDb, sql: string, args: openArray[Arg], st, body: untyped) =
  let st = db.prep(sql, args)
  try:
    while st.step(): body
  finally:
    finalize(st)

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
  ## One-time file setup: journal mode and schema persist in the file, synchronous is per connection.
  # auto_vacuum only takes effect on a new file; it lets prune() give disk space back
  db.exec("PRAGMA auto_vacuum=INCREMENTAL; PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
  if db.scalar("PRAGMA auto_vacuum") != 2:   # a store from before auto_vacuum: one VACUUM rebuilds it in that mode
    logLine("store.db: one-time VACUUM to enable incremental auto_vacuum")
    db.exec("VACUUM")
  db.exec(Schema)
  if db.scalar("SELECT COUNT(*) FROM pragma_table_info('articles') WHERE name='author'") == 0:
    db.exec("ALTER TABLE articles ADD COLUMN author TEXT NOT NULL DEFAULT ''")   # stores from before bylines were kept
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

proc cutUtf8(s: string, n: int): string =
  if s.len <= n: return s
  var cut = n
  while cut > 0 and (ord(s[cut]) and 0xC0) == 0x80: dec cut
  s[0 ..< cut]

proc retentionDays*(): int =
  result = DefaultRetentionDays
  try:
    let n = parseJson(readFile(dataDir() / "config.json"))
    if n.kind == JObject: result = clamp(n{"retention_days"}.getInt(result), 1, MaxRetentionDays)
  except CatchableError: discard

proc setRetentionDays*(days: int) =
  ## Writes retention_days into config.json (other keys are kept); raises IOError/OSError on failure.
  let path = dataDir() / "config.json"
  var cfg = newJObject()
  try:
    let n = parseJson(readFile(path))
    if n.kind == JObject: cfg = n
  except CatchableError: discard
  cfg["retention_days"] = %clamp(days, 1, MaxRetentionDays)
  writeFileAtomic(path, pretty(cfg))

# -- Subscriptions ---------------------------------------------------------------

proc addSubDb(db: PDb, appId: string, spec: SubSpec, defaultInterval: int): bool =
  ## true if the subscription is new.
  let iv = if spec.intervalMin > 0: spec.intervalMin else: defaultInterval
  let existed = db.scalar("SELECT COUNT(*) FROM subscriptions WHERE app_id=?1 AND url=?2", a(appId), a(spec.url)) > 0
  discard db.run("INSERT OR IGNORE INTO feeds (url) VALUES (?1)", a(spec.url))
  discard db.run("UPDATE feeds SET orphan_since=0 WHERE url=?1", a(spec.url))
  discard db.run("INSERT OR REPLACE INTO subscriptions (app_id,url,name,interval_min) VALUES (?1,?2,?3,?4)",
                 a(appId), a(spec.url), a(spec.name), a(iv))
  discard db.run("INSERT OR IGNORE INTO cursors (app_id) VALUES (?1)", a(appId))
  if not existed:
    # the feed may already hold articles from earlier fetches: rewind so the app receives that backlog
    # (re-delivery of anything else is harmless, the app's own database ignores duplicates)
    let minId = db.scalar("SELECT COALESCE(MIN(id),0) FROM articles WHERE feed_url=?1", a(spec.url))
    if minId > 0:
      discard db.run("UPDATE cursors SET delivered_id=MIN(delivered_id,?1), acked_id=MIN(acked_id,?1) WHERE app_id=?2",
                     a(minId - 1), a(appId))
  not existed

proc removeSubDb(db: PDb, appId, url: string): bool =
  if db.run("DELETE FROM subscriptions WHERE app_id=?1 AND url=?2", a(appId), a(url)) == 0: return false
  if db.scalar("SELECT COUNT(*) FROM subscriptions WHERE url=?1", a(url)) == 0:
    discard db.run("UPDATE feeds SET orphan_since=?2 WHERE url=?1", a(url), a(nowSec()))
  true

proc storeEnsureApp*(appId: string) =
  withStore(db):
    discard db.run("INSERT OR IGNORE INTO cursors (app_id) VALUES (?1)", a(appId))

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
    result = int(db.scalar("SELECT COUNT(*) FROM subscriptions WHERE app_id=?1", a(appId)))

proc storeSetSubs*(appId: string, specs: seq[SubSpec], defaultInterval: int): tuple[added, removed: int] =
  ## Makes the app's subscriptions exactly `specs`, in one transaction.
  withStore(db):
    db.exec("BEGIN")
    var keep = initHashSet[string]()
    for s in specs:
      keep.incl s.url
      if addSubDb(db, appId, s, defaultInterval): inc result.added
    var existing: seq[string]
    eachRow(db, "SELECT url FROM subscriptions WHERE app_id=?1", [a(appId)], st):
      existing.add st.colText(0)
    for u in existing:
      if u notin keep and removeSubDb(db, appId, u): inc result.removed
    db.exec("COMMIT")

proc storeRemoveApp*(appId: string) =
  withStore(db):
    db.exec("BEGIN")
    var existing: seq[string]
    eachRow(db, "SELECT url FROM subscriptions WHERE app_id=?1", [a(appId)], st):
      existing.add st.colText(0)
    for u in existing: discard removeSubDb(db, appId, u)
    discard db.run("DELETE FROM cursors WHERE app_id=?1", a(appId))
    db.exec("COMMIT")

proc storeListSubs*(appId: string): seq[tuple[url, name: string, intervalMin: int, lastFetch: int64, articles: int64]] =
  withStore(db):
    eachRow(db, "SELECT s.url, s.name, s.interval_min, f.last_fetch, " &
                "(SELECT COUNT(*) FROM articles x WHERE x.feed_url=s.url) " &
                "FROM subscriptions s JOIN feeds f ON f.url=s.url WHERE s.app_id=?1 ORDER BY s.url",
            [a(appId)], st):
      result.add (st.colText(0), st.colText(1), int(st.colInt(2)), st.colInt(3), st.colInt(4))

# -- Fetch side --------------------------------------------------------------------

proc storeDueFeeds*(): tuple[due: seq[DueFeed], nextMs: int64] =
  ## Feeds whose own interval (the smallest among their subscribers) has elapsed, and the milliseconds
  ## until the next one becomes due (-1 = no subscribed feed at all).
  result.nextMs = -1
  withStore(db):
    let now = nowSec()
    eachRow(db, "SELECT f.url, f.last_fetch, (SELECT MIN(s.interval_min) FROM subscriptions s WHERE s.url=f.url) AS iv " &
                "FROM feeds f WHERE iv IS NOT NULL", [], st):
      let last = st.colInt(1)
      let iv = st.colInt(2) * 60
      let dueAt = last + iv
      if last == 0 or dueAt <= now:
        result.due.add DueFeed(url: st.colText(0), intervalSec: int(iv), forced: last == 0)
      else:
        let ms = (dueAt - now) * 1000
        if result.nextMs < 0 or ms < result.nextMs: result.nextMs = ms

proc storeForce*(appId: string): int =
  ## Makes the app's feeds (all feeds for "") due now, ignoring backoff; returns how many.
  withStore(db):
    result =
      if appId.len == 0: db.run("UPDATE feeds SET last_fetch=0 WHERE orphan_since=0")
      else: db.run("UPDATE feeds SET last_fetch=0 WHERE url IN (SELECT url FROM subscriptions WHERE app_id=?1)", a(appId))

proc storeTouch*(urls: seq[string]) =
  ## Marks fetch attempts (also failed ones) so a broken feed is retried after its interval, not in a loop.
  withStore(db):
    db.exec("BEGIN")
    let upd = db.prepare("UPDATE feeds SET last_fetch=?2 WHERE url=?1")
    try:
      let now = nowSec()
      for u in urls: discard db.runPrepared(upd, a(u), a(now))
    finally:
      finalize(upd)
    db.exec("COMMIT")

proc merge*(total: var FetchStats, part: FetchStats) =
  ## Adds the stats of one ingest batch to the cycle's totals.
  total.feedsOk += part.feedsOk
  total.feedsFailed += part.feedsFailed
  total.fresh += part.fresh
  if total.firstError.len == 0: total.firstError = part.firstError

proc storeActiveUrls*(): seq[string] =
  withStore(db):
    eachRow(db, "SELECT url FROM feeds WHERE orphan_since=0", [], st): result.add st.colText(0)

proc storeKnownKeys*(): HashSet[string] =
  ## feedcore item keys (itemKey: feed#guid, else the link) of articles seen before; feedcore compares its
  ## own keys with these to decide "does this fetch bring anything new?" (drives the quiet-feed backoff).
  withStore(db):
    eachRow(db, "SELECT ckey FROM seen WHERE ckey != '' ORDER BY seen_at DESC LIMIT 50000", [], st): result.incl st.colText(0)

proc storeIngest*(results: seq[FeedResult]): FetchStats =
  withStore(db):
    let now = nowSec()
    db.exec("BEGIN")
    let touch = db.prepare("UPDATE feeds SET last_fetch=?2 WHERE url=?1")
    # per feed: the same article in another feed (another url of the same site) is new there
    let addSeen = db.prepare("INSERT OR IGNORE INTO seen (feed_url,url,seen_at,ckey) SELECT ?1,?2,?3,?4 " &
                             "WHERE NOT EXISTS (SELECT 1 FROM seen WHERE feed_url='' AND url=?2)")
    let fixKey = db.prepare("UPDATE seen SET ckey=?3 WHERE feed_url IN (?1,'') AND url=?2 AND ckey=''")
    let addArticle = db.prepare("INSERT INTO articles (url,feed_url,feed_title,title,guid,summary,content,image_url," &
                                "published_at,fetched_at,author) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11)")
    try:
      for r in results:
        discard db.runPrepared(touch, a(r.url), a(now))
        if not r.ok:
          inc result.feedsFailed
          if result.firstError.len == 0: result.firstError = r.url & ": " & r.error
          continue
        inc result.feedsOk
        for item in r.items:
          if item.link.len == 0 or item.title.len == 0: continue
          # `seen` outlives the article, so an article deleted after its acks is not fetched back in
          let key = itemKey(item)
          if db.runPrepared(addSeen, a(r.url), a(item.link), a(now), a(key)) == 0:
            # already known; rows from before the ckey column get their key now
            discard db.runPrepared(fixKey, a(r.url), a(item.link), a(key))
            continue
          let ts = item.publishedTime.toUnix
          discard db.runPrepared(addArticle, a(item.link), a(r.url), a(item.feedTitle), a(item.title), a(item.guid),
                                 a(item.summary), a(cutUtf8(item.body, MaxContentBytes)), a(item.imageUrl),
                                 a(if ts > 0: min(ts, now) else: now), a(now), a(item.author))
          inc result.fresh
    finally:
      for st in [touch, addSeen, fixKey, addArticle]: finalize(st)
    db.exec("COMMIT")

# -- Delivery side -----------------------------------------------------------------

proc storePending*(appId: string, limit: int): tuple[items: seq[FeedItem], maxId: int64] =
  ## The next batch of articles of the app's feeds that it has not been given yet.
  ## The ids are picked and sorted first (covering idx_articles_feed), then the full rows are read by
  ## primary key: sorting the rows themselves put every content column through a temp B-tree (~5x slower).
  withStore(db):
    eachRow(db, "SELECT id,url,feed_url,feed_title,title,guid,summary,content,image_url,published_at,author FROM articles " &
                "WHERE id IN (SELECT id FROM articles " &
                "WHERE id > COALESCE((SELECT delivered_id FROM cursors WHERE app_id=?1),0) " &
                "AND feed_url IN (SELECT url FROM subscriptions WHERE app_id=?1) ORDER BY id LIMIT ?2) ORDER BY id",
            [a(appId), a(limit)], st):
      result.maxId = st.colInt(0)
      result.items.add FeedItem(link: st.colText(1), feedUrl: st.colText(2), feedTitle: st.colText(3),
                                title: st.colText(4), guid: st.colText(5), summary: st.colText(6),
                                body: st.colText(7), imageUrl: st.colText(8),
                                publishedTime: fromUnix(st.colInt(9)), author: st.colText(10))

proc storeMarkDelivered*(appId: string, id: int64) =
  withStore(db):
    discard db.run("UPDATE cursors SET delivered_id=MAX(delivered_id,?2) WHERE app_id=?1", a(appId), a(id))

proc storeCursor*(appId: string): CursorInfo =
  withStore(db):
    eachRow(db, "SELECT delivered_id, acked_id FROM cursors WHERE app_id=?1", [a(appId)], st):
      result.delivered = st.colInt(0)
      result.acked = st.colInt(1)
    result.unacked = db.scalar("SELECT COUNT(*) FROM articles WHERE id > ?2 AND " &
                               "feed_url IN (SELECT url FROM subscriptions WHERE app_id=?1)",
                               a(appId), a(result.acked))

proc storeAck*(appId: string, upTo: int64): CursorInfo =
  ## Raises the app's acked_id to `upTo`, but never past what was delivered and never backwards.
  withStore(db):
    discard db.run("UPDATE cursors SET acked_id=MAX(acked_id,MIN(?2,delivered_id)) WHERE app_id=?1",
                   a(appId), a(upTo))
    eachRow(db, "SELECT delivered_id, acked_id FROM cursors WHERE app_id=?1", [a(appId)], st):
      result.delivered = st.colInt(0)
      result.acked = st.colInt(1)

# -- Retention ---------------------------------------------------------------------

proc pruneAcked(db: PDb): int =
  ## Deletes what every current subscriber of the article's feed has acked. The lowest acked id is
  ## worked out once per feed, the delete itself runs on idx_articles_feed.
  var limits: seq[(string, int64)]
  eachRow(db, "SELECT s.url, MIN(c.acked_id) FROM subscriptions s JOIN cursors c ON c.app_id=s.app_id GROUP BY s.url",
          [], st):
    if st.colInt(1) > 0: limits.add (st.colText(0), st.colInt(1))
  for (url, upTo) in limits:
    result += db.run("DELETE FROM articles WHERE feed_url=?1 AND id<=?2", a(url), a(upTo))

proc storePruneAcked*() =
  ## The cheap part of storePrune, run after every ack so acked articles leave the store at once.
  withStore(db):
    db.exec("BEGIN")
    let acked = pruneAcked(db)
    db.exec("COMMIT")
    if acked > 0: db.exec("PRAGMA incremental_vacuum;")

proc storePrune*() =
  ## Deletes what every subscriber has acked, then (safety net) whatever outlived retention_days.
  ## The scheduler runs it about once an hour; set_config runs it at once.
  withStore(db):
    let now = nowSec()
    let days = retentionDays()
    db.exec("BEGIN")
    let acked = pruneAcked(db)
    let cutoff = now - OrphanGraceSec
    var orphans = db.run("DELETE FROM articles WHERE feed_url IN " &
                         "(SELECT url FROM feeds WHERE orphan_since>0 AND orphan_since<?1)", a(cutoff))
    discard db.run("DELETE FROM feeds WHERE orphan_since>0 AND orphan_since<?1", a(cutoff))
    # after the two rules above, what is left here was never acked by some subscriber
    let expired = db.run("DELETE FROM articles WHERE fetched_at < ?1", a(now - int64(days) * 86400))
    discard db.run("DELETE FROM seen WHERE seen_at < ?1", a(now - SeenKeepSec))
    db.exec("COMMIT")
    if expired > 0: logLine("retention: dropped " & $expired & " article(s) that were never acked by every subscriber")
    if acked + orphans + expired > 0:
      # hand the freed pages back to the file system and keep the WAL from lingering
      db.exec("PRAGMA incremental_vacuum;")
      db.exec("PRAGMA wal_checkpoint(TRUNCATE);")
