## The app subscription queries of the daemon store, shared by the Windows and the Linux feedstore.nim. Included (not
## imported) because it uses the withStore template that each of them defines for its own prepareStore.

# -- Subscriptions ---------------------------------------------------------------

proc addSubDb(db: PDb, appId: string, spec: SubSpec, defaultInterval, defaultMaxInterval: int): bool =
  ## true if the subscription is new.
  let intervalMinutes = if spec.intervalMin > 0: spec.intervalMin else: defaultInterval
  let maxIntervalMinutes = if spec.maxIntervalMin > 0: spec.maxIntervalMin else: defaultMaxInterval
  let existed = db.scalar("SELECT COUNT(*) FROM subscriptions WHERE app_id=?1 AND url=?2", sqlArg(appId), sqlArg(spec.url)) > 0
  discard db.run("INSERT OR IGNORE INTO feeds (url) VALUES (?1)", sqlArg(spec.url))
  discard db.run("UPDATE feeds SET orphan_since=0 WHERE url=?1", sqlArg(spec.url))
  discard db.run("INSERT OR REPLACE INTO subscriptions (app_id,url,name,interval_min,max_interval_min) VALUES (?1,?2,?3,?4,?5)",
                 sqlArg(appId), sqlArg(spec.url), sqlArg(spec.name), sqlArg(intervalMinutes), sqlArg(maxIntervalMinutes))
  discard db.run("INSERT OR IGNORE INTO cursors (app_id) VALUES (?1)", sqlArg(appId))
  if not existed:
    # the feed may already hold articles from earlier fetches: rewind so the app receives that backlog
    # (re-delivery of anything else is harmless, the app's own database ignores duplicates)
    let minId = db.scalar("SELECT COALESCE(MIN(id),0) FROM articles WHERE feed_url=?1", sqlArg(spec.url))
    if minId > 0:
      discard db.run("UPDATE cursors SET delivered_id=MIN(delivered_id,?1), acked_id=MIN(acked_id,?1) WHERE app_id=?2",
                     sqlArg(minId - 1), sqlArg(appId))
  not existed

proc removeSubDb(db: PDb, appId, url: string): bool =
  if db.run("DELETE FROM subscriptions WHERE app_id=?1 AND url=?2", sqlArg(appId), sqlArg(url)) == 0: return false
  if db.scalar("SELECT COUNT(*) FROM subscriptions WHERE url=?1", sqlArg(url)) == 0:
    discard db.run("UPDATE feeds SET orphan_since=?2 WHERE url=?1", sqlArg(url), sqlArg(nowSec()))
  true

proc storeEnsureApp*(appId: string) =
  withStore(db):
    discard db.run("INSERT OR IGNORE INTO cursors (app_id) VALUES (?1)", sqlArg(appId))

proc storeAddSub*(appId: string, spec: SubSpec, defaultInterval: int, defaultMaxInterval = 0): bool =
  withStore(db):
    db.exec("BEGIN")
    result = addSubDb(db, appId, spec, defaultInterval, defaultMaxInterval)
    db.exec("COMMIT")

proc storeRemoveSub*(appId, url: string): bool =
  withStore(db):
    db.exec("BEGIN")
    result = removeSubDb(db, appId, url)
    db.exec("COMMIT")

proc storeSubCount*(appId: string): int =
  withStore(db):
    result = int(db.scalar("SELECT COUNT(*) FROM subscriptions WHERE app_id=?1", sqlArg(appId)))

proc storeSetSubs*(appId: string, specs: seq[SubSpec], defaultInterval: int, defaultMaxInterval = 0): tuple[added, removed: int] =
  ## Makes the app's subscriptions exactly `specs`, in one transaction.
  withStore(db):
    db.exec("BEGIN")
    var subscribedUrls = initHashSet[string]()
    for spec in specs:
      subscribedUrls.incl spec.url
      if addSubDb(db, appId, spec, defaultInterval, defaultMaxInterval): inc result.added
    var existingUrls: seq[string]
    eachRow(db, "SELECT url FROM subscriptions WHERE app_id=?1", [sqlArg(appId)], row):
      existingUrls.add row.colText(0)
    for url in existingUrls:
      if url notin subscribedUrls and removeSubDb(db, appId, url): inc result.removed
    db.exec("COMMIT")

proc storeRemoveApp*(appId: string) =
  withStore(db):
    db.exec("BEGIN")
    var existingUrls: seq[string]
    eachRow(db, "SELECT url FROM subscriptions WHERE app_id=?1", [sqlArg(appId)], row):
      existingUrls.add row.colText(0)
    for url in existingUrls: discard removeSubDb(db, appId, url)
    discard db.run("DELETE FROM cursors WHERE app_id=?1", sqlArg(appId))
    db.exec("COMMIT")

proc storeListSubs*(appId: string): seq[tuple[url, name: string, intervalMin, maxIntervalMin: int, lastFetch: int64, articles: int64]] =
  withStore(db):
    eachRow(db, "SELECT s.url, s.name, s.interval_min, s.max_interval_min, f.last_fetch, " &
                "(SELECT COUNT(*) FROM articles x WHERE x.feed_url=s.url) " &
                "FROM subscriptions s JOIN feeds f ON f.url=s.url WHERE s.app_id=?1 ORDER BY s.url",
            [sqlArg(appId)], row):
      result.add (row.colText(0), row.colText(1), int(row.colInt(2)), int(row.colInt(3)), row.colInt(4), row.colInt(5))
