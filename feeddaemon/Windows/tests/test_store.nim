## Unit tests of the daemon's store retention (feedstore.nim): an article leaves the store once every
## subscriber of its feed has acked it, an orphaned feed after its grace period, anything else after
## retention_days. Runs in-process against a store.db in a temp dir. Run from the project directory:
##   nim c -r tests/test_store.nim
## (The fetch backoff arithmetic is feedcore's and is tested in common/feedcore/tests/test_features.nim.)
import unittest2
import std/[os, times]
import sqlite
import feedcore/types
import feeddaemon/[common, feedstore]

let dir = getTempDir() / ("feeddaemon_unit_" & $getCurrentProcessId())
removeDir(dir)
putEnv("FEEDDAEMON_DATA", dir)   # before the first store call: the store opens store.db lazily

const Day = 86400'i64

proc dbScalar(sql: string): int =
  ## Reads through a second connection (WAL lets it see the daemon connection's commits).
  let db = openDb(dataDir() / "store.db")
  defer: close(db)
  let st = db.prepare(sql)
  defer: finalize(st)
  if st.step(): int(st.colInt(0)) else: 0

proc dbExec(sql: string) =
  let db = openDb(dataDir() / "store.db")
  db.exec(sql)
  close(db)

proc articlesOf(feed: string): int = dbScalar("SELECT COUNT(*) FROM articles WHERE feed_url='" & feed & "'")

proc ingest(feed: string, n: int) =
  var r = FeedResult(url: feed, ok: true)
  for i in 1 .. n:
    r.items.add FeedItem(link: feed & "/item" & $i, title: "item " & $i, feedUrl: feed)
  discard storeIngest(@[r])

proc subscribe(app, feed: string) =
  storeEnsureApp(app)
  discard storeAddSub(app, SubSpec(url: feed), 15)

proc deliverAll(app: string): int64 =
  ## Gives the app everything pending and returns the highest id it got.
  result = storePending(app, 1000).maxId
  storeMarkDelivered(app, result)

suite "prune: acked articles":
  test "an article stays until every subscriber of its feed has acked it":
    let feed = "http://test.invalid/both"
    subscribe("app_a", feed)
    subscribe("app_b", feed)
    ingest(feed, 3)
    let top = deliverAll("app_a")
    check deliverAll("app_b") == top
    discard storeAck("app_a", top)
    storePruneAcked()
    check articlesOf(feed) == 3          # app_b has acked nothing yet
    discard storeAck("app_b", top - 1)
    storePruneAcked()
    check articlesOf(feed) == 1          # up to the lowest ack of the two
    discard storeAck("app_b", top)
    storePruneAcked()
    check articlesOf(feed) == 0

  test "an ack beyond what was delivered is clamped, and never moves backwards":
    let feed = "http://test.invalid/clamp"
    subscribe("app_c", feed)
    ingest(feed, 2)
    let top = deliverAll("app_c")
    check storeAck("app_c", top + 1000).acked == top
    check storeAck("app_c", 1).acked == top
    storePruneAcked()
    check articlesOf(feed) == 0

  test "articles of other feeds are not touched":
    let acked = "http://test.invalid/other_acked"
    let kept = "http://test.invalid/other_kept"
    subscribe("app_d", acked)
    subscribe("app_e", kept)
    ingest(acked, 2)
    ingest(kept, 2)
    discard storeAck("app_d", deliverAll("app_d"))
    storePruneAcked()
    check articlesOf(acked) == 0
    check articlesOf(kept) == 2

suite "prune: orphans and retention":
  test "an unsubscribed feed keeps its articles for the grace period, then goes with them":
    let feed = "http://test.invalid/orphan"
    subscribe("app_f", feed)
    ingest(feed, 2)
    check storeRemoveSub("app_f", feed)
    storePrune()
    check articlesOf(feed) == 2          # one week of grace
    dbExec("UPDATE feeds SET orphan_since=" & $(getTime().toUnix - 8 * Day) & " WHERE url='" & feed & "'")
    storePrune()
    check articlesOf(feed) == 0
    check dbScalar("SELECT COUNT(*) FROM feeds WHERE url='" & feed & "'") == 0

  test "a feed that is subscribed again is no longer an orphan":
    let feed = "http://test.invalid/revived"
    subscribe("app_g", feed)
    ingest(feed, 1)
    check storeRemoveSub("app_g", feed)
    check dbScalar("SELECT orphan_since FROM feeds WHERE url='" & feed & "'") > 0
    subscribe("app_g", feed)
    check dbScalar("SELECT orphan_since FROM feeds WHERE url='" & feed & "'") == 0
    storePrune()
    check articlesOf(feed) == 1

  test "unacked articles older than retention_days are dropped, younger ones stay":
    let feed = "http://test.invalid/retention"
    subscribe("app_h", feed)
    ingest(feed, 2)
    let old = getTime().toUnix - 31 * Day   # the default retention is 30 days
    dbExec("UPDATE articles SET fetched_at=" & $old & " WHERE url='" & feed & "/item1'")
    storePrune()
    check articlesOf(feed) == 1
    check dbScalar("SELECT COUNT(*) FROM articles WHERE url='" & feed & "/item2'") == 1

  test "retention_days from config.json applies":
    let feed = "http://test.invalid/retention7"
    subscribe("app_i", feed)
    ingest(feed, 1)
    setRetentionDays(7)
    defer: setRetentionDays(30)
    dbExec("UPDATE articles SET fetched_at=" & $(getTime().toUnix - 8 * Day) & " WHERE feed_url='" & feed & "'")
    storePrune()
    check articlesOf(feed) == 0

  test "the dedup memory is dropped after 60 days, so older items are not remembered forever":
    let feed = "http://test.invalid/seen"
    subscribe("app_j", feed)
    ingest(feed, 1)
    check dbScalar("SELECT COUNT(*) FROM seen WHERE url='" & feed & "/item1'") == 1
    dbExec("UPDATE seen SET seen_at=" & $(getTime().toUnix - 61 * Day) & " WHERE url='" & feed & "/item1'")
    storePrune()
    check dbScalar("SELECT COUNT(*) FROM seen WHERE url='" & feed & "/item1'") == 0

try: removeDir(dir)
except CatchableError: discard
