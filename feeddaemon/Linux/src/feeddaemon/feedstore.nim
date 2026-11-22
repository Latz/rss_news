## The daemon's own durable store, ~/.local/share/feeddaemon/store.db: which feeds the apps want
## (subscriptions), what was fetched (articles), and how far each app has taken it (cursors).
## The part shared with the Windows daemon (schema, retention, fetch side, cursors) is common/src/storebase.nim.
##
## Here the store is the system of record: articles are served to every subscriber through `articles`
## (pull by id cursor), local apps and remote clients alike.
##
## Every proc runs under one lock on one connection that stays open: closing a WAL database after a
## write checkpoints and syncs it (~100x the cost of the write itself), and that happened once per
## ingest batch / status / cursor update. Idle cost is the open file handle and SQLite's small page cache.
import std/[json, sets, locks, times, os, tables]
import feedcore/[types, identity, atomicwrite]
import sqlite
import ./common
import ../../../common/src/storecore
export storecore.SubSpec

include ../../../common/src/storebase

# -- Fetch side (Linux only) -------------------------------------------------------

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

type AppRun* = tuple[at: int64, status: string, fresh: int]

var
  runLock: Lock
  appRuns: Table[string, AppRun]   # in memory only: shown by `status`, empty again after a restart
runLock.initLock()

proc storeNoteRun*(results: seq[FeedResult], stats: FetchStats) =
  ## Remembers per app when its feeds were last fetched, how that went and how many articles were new.
  var appUrls: seq[(string, string)]
  withStore(db):
    eachRow(db, "SELECT app_id, url FROM subscriptions", [], row): appUrls.add (row.colText(0), row.colText(1))
  var ok: Table[string, bool]
  for feedResult in results: ok[feedResult.url] = feedResult.ok
  var feeds, failed, fresh: Table[string, int]
  for (appId, url) in appUrls:
    if url notin ok: continue
    feeds.mgetOrPut(appId, 0) += 1
    if not ok[url]: failed.mgetOrPut(appId, 0) += 1
    fresh.mgetOrPut(appId, 0) += stats.freshByUrl.getOrDefault(url, 0)
  {.cast(gcsafe).}:
    withLock runLock:
      for appId, feedCount in feeds:
        let failedCount = failed.getOrDefault(appId, 0)
        appRuns[appId] = (nowSec(), (if failedCount == 0: "ok" else: $failedCount & " of " & $feedCount & " feed(s) failed"), fresh[appId])

proc storeAppRun*(appId: string): AppRun =
  {.cast(gcsafe).}:
    withLock runLock:
      return appRuns.getOrDefault(appId, (0'i64, "registered", 0))

# -- Push side ----------------------------------------------------------------------

proc storeNewSince*(appId: string, afterId: int64): tuple[count, maxId: int64] =
  ## How many articles of the app's feeds are newer than `afterId`, and the newest id (push streams).
  withStore(db):
    eachRow(db, "SELECT COUNT(*), COALESCE(MAX(id),0) FROM articles WHERE id > ?2 AND " &
                "feed_url IN (SELECT url FROM subscriptions WHERE app_id=?1)", [sqlArg(appId), sqlArg(afterId)], row):
      result = (row.colInt(0), row.colInt(1))

# -- Retention ---------------------------------------------------------------------

proc maxAgeSeconds*(): int64 = maxAgeSeconds(retentionDays())

proc storePrune*() =
  ## The dedup memory must outlive the fetch age window (the retention) by 30 days.
  storePrune(maxAgeSeconds() + 30 * 86400)
