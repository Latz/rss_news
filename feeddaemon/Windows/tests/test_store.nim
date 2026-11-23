## Unit tests of the daemon's store retention (feedstore.nim): an ack deletes nothing, an orphaned feed
## goes after its grace period, anything else after retention_days. Runs in-process against a store.db in a temp dir. Run from the project directory:
##   nim c -r tests/test_store.nim
## (The fetch backoff arithmetic is feedcore's and is tested in common/feedcore/tests/test_features.nim.)
import unittest2
import std/[os, times, sets, sequtils]
import sqlite
import feedcore/[types, identity, fetchschedule]
import feeddaemon/[common, feedstore]

let dir = getTempDir() / ("feeddaemon_unit_" & $getCurrentProcessId())
removeDir(dir)
putEnv("FEEDDAEMON_DATA", dir)   # before the first store call: the store opens store.db lazily

const Day = 86400'i64

proc dbScalar(sql: string): int =
  ## Reads through a second connection (WAL lets it see the daemon connection's commits).
  let db = openDb(dataDir() / "store.db")
  defer: close(db)
  let statement = db.prepare(sql)
  defer: finalize(statement)
  if statement.step(): int(statement.colInt(0)) else: 0

proc dbExec(sql: string) =
  let db = openDb(dataDir() / "store.db")
  db.exec(sql)
  close(db)

# A store from before per-feed dedup (`seen` keyed by the url alone), written before the first store call opens
# and migrates it: one remembered url whose article is still stored, one whose article is gone.
const OldFeed = "http://old.invalid/feed"
createDir(dir)
block:
  let db = openDb(dir / "store.db")
  db.exec("""
CREATE TABLE articles (id INTEGER PRIMARY KEY AUTOINCREMENT, url TEXT NOT NULL, feed_url TEXT NOT NULL,
  feed_title TEXT NOT NULL DEFAULT '', title TEXT NOT NULL, guid TEXT NOT NULL DEFAULT '', summary TEXT NOT NULL DEFAULT '',
  content TEXT NOT NULL DEFAULT '', image_url TEXT NOT NULL DEFAULT '', published_at INTEGER NOT NULL, fetched_at INTEGER NOT NULL);
CREATE TABLE seen (url TEXT PRIMARY KEY, seen_at INTEGER NOT NULL);
CREATE INDEX idx_seen_at ON seen(seen_at);
""")
  let now = $getTime().toUnix
  db.exec("INSERT INTO articles (url,feed_url,title,published_at,fetched_at) VALUES ('" & OldFeed & "/kept','" &
          OldFeed & "','kept'," & now & "," & now & ")")
  db.exec("INSERT INTO seen (url,seen_at) VALUES ('" & OldFeed & "/kept'," & now & "), ('" & OldFeed & "/gone'," & now & ")")
  close(db)

proc articlesOf(feed: string): int = dbScalar("SELECT COUNT(*) FROM articles WHERE feed_url='" & feed & "'")

proc ingest(feed: string, articleCount: int) =
  var feedResult = FeedResult(url: feed, ok: true)
  for index in 1 .. articleCount:
    feedResult.items.add FeedItem(link: feed & "/item" & $index, title: "item " & $index, feedUrl: feed)
  discard storeIngest(@[feedResult])

proc ingestLinks(feed: string, links: openArray[string]): int =
  ## Ingests one fetch of `feed` with these article urls; returns how many were new.
  var feedResult = FeedResult(url: feed, ok: true)
  for link in links: feedResult.items.add FeedItem(link: link, title: link, feedUrl: feed)
  storeIngest(@[feedResult]).fresh

proc subscribe(app, feed: string) =
  storeEnsureApp(app)
  discard storeAddSub(app, SubSpec(url: feed), 15)

proc deliverAll(app: string): int64 =
  ## Gives the app everything pending and returns the highest id it got.
  result = storePending(app, 1000).maxId
  storeMarkDelivered(app, result)

suite "max backoff interval":
  test "the smallest non-zero maximum among the subscribers wins; none set = 0 (the 1-day default)":
    let feed = "http://test.invalid/maxiv"
    storeEnsureApp("app_m1")
    storeEnsureApp("app_m2")
    discard storeAddSub("app_m1", SubSpec(url: feed), 15)
    check storeDueFeeds().due.filterIt(it.url == feed)[0].maxIntervalSec == 0
    discard storeAddSub("app_m1", SubSpec(url: feed, maxIntervalMin: 600), 15)
    discard storeAddSub("app_m2", SubSpec(url: feed), 15, 120)   # app default applies when the feed has none
    check storeDueFeeds().due.filterIt(it.url == feed)[0].maxIntervalSec == 120 * 60
    check storeListSubs("app_m1")[0].maxIntervalMin == 600

suite "ack":
  test "an ack only moves the cursor: nothing is deleted, not even when every subscriber acked":
    let feed = "http://test.invalid/both"
    subscribe("app_a", feed)
    subscribe("app_b", feed)
    ingest(feed, 3)
    let top = deliverAll("app_a")
    check deliverAll("app_b") == top
    check storeAck("app_a", top).acked == top
    check storeAck("app_b", top).acked == top
    storePrune()
    check articlesOf(feed) == 3

  test "an ack beyond what was delivered is clamped, and never moves backwards":
    let feed = "http://test.invalid/clamp"
    subscribe("app_c", feed)
    ingest(feed, 2)
    let top = deliverAll("app_c")
    check storeAck("app_c", top + 1000).acked == top
    check storeAck("app_c", 1).acked == top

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

  test "a prune larger than one step (2000 rows) still removes everything and frees the pages":
    let feed = "http://test.invalid/bulk"
    subscribe("app_bulk", feed)
    ingest(feed, 4500)
    check storeRemoveSub("app_bulk", feed)
    dbExec("UPDATE feeds SET orphan_since=" & $(getTime().toUnix - 8 * Day) & " WHERE url='" & feed & "'")
    storePrune()
    check articlesOf(feed) == 0
    check dbScalar("SELECT COUNT(*) FROM feeds WHERE url='" & feed & "'") == 0
    check dbScalar("PRAGMA freelist_count") == 0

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
    let staleUnix = getTime().toUnix - 31 * Day   # the default retention is 30 days
    dbExec("UPDATE articles SET fetched_at=" & $staleUnix & " WHERE url='" & feed & "/item1'")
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

  test "retention_days 0 keeps articles for ever":
    let feed = "http://test.invalid/forever"
    subscribe("app_k", feed)
    ingest(feed, 1)
    setRetentionDays(0)
    defer: setRetentionDays(30)
    dbExec("UPDATE articles SET fetched_at=" & $(getTime().toUnix - 400 * Day) & " WHERE feed_url='" & feed & "'")
    storePrune()
    check articlesOf(feed) == 1

  test "the dedup memory is dropped after 60 days, so older items are not remembered forever":
    let feed = "http://test.invalid/seen"
    subscribe("app_j", feed)
    ingest(feed, 1)
    check dbScalar("SELECT COUNT(*) FROM seen WHERE url='" & feed & "/item1'") == 1
    dbExec("UPDATE seen SET seen_at=" & $(getTime().toUnix - 61 * Day) & " WHERE url='" & feed & "/item1'")
    storePrune()
    check dbScalar("SELECT COUNT(*) FROM seen WHERE url='" & feed & "/item1'") == 0

suite "dedup per feed":
  test "an old store is rebuilt: a stored article keeps its feed, a gone one still blocks every feed":
    check dbScalar("SELECT COUNT(*) FROM seen WHERE feed_url='" & OldFeed & "' AND url='" & OldFeed & "/kept'") == 1
    check dbScalar("SELECT COUNT(*) FROM seen WHERE feed_url='' AND url='" & OldFeed & "/gone'") == 1
    check ingestLinks("http://other.invalid/feed", [OldFeed & "/gone"]) == 0
    check ingestLinks(OldFeed, [OldFeed & "/kept"]) == 0
    check ingestLinks("http://other.invalid/feed", [OldFeed & "/kept"]) == 1
    # rows from before the item keys get theirs when the feed brings the article again
    check dbScalar("SELECT COUNT(*) FROM seen WHERE url='" & OldFeed & "/kept' AND ckey=''") == 0
    check dbScalar("SELECT COUNT(*) FROM seen WHERE feed_url='' AND url='" & OldFeed & "/gone' AND ckey!=''") == 1

  test "the same article in a second feed (another url of the same site) is new there, once per feed":
    let firstFeed = "http://site.invalid/rss.xml"
    let secondFeed = "http://site.invalid/rss.rdf"
    subscribe("app_x", firstFeed)
    subscribe("app_y", secondFeed)
    let links = ["http://site.invalid/story1", "http://site.invalid/story2"]
    check ingestLinks(firstFeed, links) == 2
    check ingestLinks(secondFeed, links) == 2
    check ingestLinks(firstFeed, links) == 0
    check ingestLinks(secondFeed, links) == 0
    check storePending("app_y", 1000).items.len == 2

suite "known keys":
  test "feedcore gets its own item keys, so a fetch of known items counts as quiet":
    let feed = "http://guid.invalid/feed"
    subscribe("app_g", feed)
    var feedResult = FeedResult(url: feed, ok: true)
    feedResult.items.add FeedItem(link: feed & "/a", title: "a", guid: "guid-a", feedUrl: feed)
    feedResult.items.add FeedItem(link: feed & "/b", title: "b", feedUrl: feed)
    discard storeIngest(@[feedResult])
    let known = storeKnownKeys()
    for item in feedResult.items: check itemKey(item) in known
    check not feedHasNewItems(feedResult.items, known)
    check feedHasNewItems(@[FeedItem(link: feed & "/c", title: "c", guid: "guid-c", feedUrl: feed)], known)

suite "categories":
  test "the item's <category> list is kept through ingest and delivery":
    let feed = "http://cats.invalid/feed"
    subscribe("app_cat", feed)
    discard storeIngest(@[FeedResult(url: feed, ok: true, items: @[
      FeedItem(link: feed & "/a", title: "a", feedUrl: feed, categories: @["Politik", "Welt"]),
      FeedItem(link: feed & "/b", title: "b", feedUrl: feed)])])
    let items = storePending("app_cat", 10).items
    check items.len == 2 and items[0].categories == @["Politik", "Welt"] and items[1].categories.len == 0

suite "a failed write does not wedge the store":
  test "after an error inside a transaction the next write still works":
    let feed = "http://wedge.invalid/feed"
    subscribe("app_w", feed)
    dbExec("DROP TABLE seen")   # storeIngest has begun its transaction when it finds the table gone
    expect(CatchableError): ingest(feed, 1)
    dbExec("CREATE TABLE seen (feed_url TEXT NOT NULL, url TEXT NOT NULL, seen_at INTEGER NOT NULL, " &
           "ckey TEXT NOT NULL DEFAULT '', PRIMARY KEY (feed_url, url))")
    ingest(feed, 2)
    check articlesOf(feed) == 2

try: removeDir(dir)
except CatchableError: discard
