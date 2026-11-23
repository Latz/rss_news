discard """
  matrix: "-d:debug; -d:release"
"""
## Unit tests of the daemon's store retention (feedstore.nim): articles are removed by age
## (retention_days, 0 = keep) and with a feed nobody has subscribed to for a week, never by an ack, and
## the dedup memory `seen` outlives the fetch age window. Runs in-process against a store.db in a temp
## dir. Run from the project directory:
##   nim c -r tests/test_store.nim
## (The fetch backoff arithmetic is feedcore's and is tested in common/feedcore/tests/test_features.nim.)
import unittest2
import std/[os, times, sequtils]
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

proc ingest(feed: string, n: int) =
  var r = FeedResult(url: feed, ok: true)
  for i in 1 .. n:
    r.items.add FeedItem(link: feed & "/item" & $i, title: "item " & $i, feedUrl: feed)
  discard storeIngest(@[r])

proc ingestLinks(feed: string, links: openArray[string]): int =
  ## Ingests one fetch of `feed` with these article urls; returns how many were new.
  var r = FeedResult(url: feed, ok: true)
  for link in links: r.items.add FeedItem(link: link, title: link, feedUrl: feed)
  storeIngest(@[r]).fresh

proc subscribe(app, feed: string) =
  discard storeAddSub(app, SubSpec(url: feed), 15)

proc ageArticles(feed: string, days: int) =
  dbExec("UPDATE articles SET fetched_at=" & $(getTime().toUnix - days * Day) & " WHERE feed_url='" & feed & "'")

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

suite "prune: age":
  test "unacked articles older than retention_days are dropped, younger ones stay":
    let feed = "http://test.invalid/retention"
    subscribe("app_a", feed)
    ingest(feed, 2)
    dbExec("UPDATE articles SET fetched_at=" & $(getTime().toUnix - 31 * Day) & " WHERE url='" & feed & "/item1'")
    storePrune()   # the default retention is 30 days
    check articlesOf(feed) == 1
    check dbScalar("SELECT COUNT(*) FROM articles WHERE url='" & feed & "/item2'") == 1

  test "retention_days from config.json applies":
    let feed = "http://test.invalid/retention7"
    subscribe("app_b", feed)
    ingest(feed, 1)
    setRetentionDays(7)
    defer: setRetentionDays(30)
    ageArticles(feed, 8)
    storePrune()
    check articlesOf(feed) == 0

  test "retention_days 0 keeps articles for ever":
    let feed = "http://test.invalid/forever"
    subscribe("app_c", feed)
    ingest(feed, 1)
    setRetentionDays(0)
    defer: setRetentionDays(30)
    ageArticles(feed, 400)
    storePrune()
    check articlesOf(feed) == 1

  test "an ack does not delete anything":
    let feed = "http://test.invalid/acked"
    subscribe("app_d", feed)
    ingest(feed, 2)
    let top = storeArticles("app_d", 0, 100)[1].id
    storeMarkDelivered("app_d", top)
    check storeAck("app_d", top).acked == top
    check storeAck("app_d", top + 1000).acked == top   # clamped to what was delivered
    check storeAck("app_d", 1).acked == top            # never backwards
    storePrune()
    check articlesOf(feed) == 2
    check storeCursor("app_d").unacked == 0

suite "prune: orphans":
  test "an unsubscribed feed keeps its articles for the grace period, then goes with them":
    let feed = "http://test.invalid/orphan"
    subscribe("app_e", feed)
    ingest(feed, 2)
    check storeRemoveSub("app_e", feed)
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
    subscribe("app_f", feed)
    ingest(feed, 1)
    check storeRemoveSub("app_f", feed)
    check dbScalar("SELECT orphan_since FROM feeds WHERE url='" & feed & "'") > 0
    subscribe("app_f", feed)
    check dbScalar("SELECT orphan_since FROM feeds WHERE url='" & feed & "'") == 0
    storePrune()
    check articlesOf(feed) == 1

  test "one subscriber leaving does not orphan a feed another app still has":
    let feed = "http://test.invalid/shared"
    subscribe("app_g", feed)
    subscribe("app_h", feed)
    ingest(feed, 1)
    check storeRemoveSub("app_g", feed)
    check dbScalar("SELECT orphan_since FROM feeds WHERE url='" & feed & "'") == 0

suite "prune: dedup memory":
  test "seen entries are kept past the fetch age window and dropped after it":
    # default retention 30 days: items older than that are never fetched, so entries older than
    # 30 + 30 days can go
    let feed = "http://test.invalid/seen"
    subscribe("app_i", feed)
    ingest(feed, 2)
    dbExec("UPDATE seen SET seen_at=" & $(getTime().toUnix - 59 * Day) & " WHERE url='" & feed & "/item1'")
    dbExec("UPDATE seen SET seen_at=" & $(getTime().toUnix - 61 * Day) & " WHERE url='" & feed & "/item2'")
    storePrune()
    check dbScalar("SELECT COUNT(*) FROM seen WHERE url='" & feed & "/item1'") == 1
    check dbScalar("SELECT COUNT(*) FROM seen WHERE url='" & feed & "/item2'") == 0

  test "an item that was seen is not stored a second time":
    let feed = "http://test.invalid/dedup"
    subscribe("app_j", feed)
    ingest(feed, 2)
    ingest(feed, 2)
    check articlesOf(feed) == 2

suite "subscribe: backlog":
  test "an app that subscribes late is rewound to the feed's earlier articles":
    let old = "http://test.invalid/backlog_old"
    let cur = "http://test.invalid/backlog_cur"
    ingest(old, 2)                       # fetched before anyone subscribed
    subscribe("app_k", cur)
    ingest(cur, 2)
    let top = storeArticles("app_k", 0, 100)[1].id
    storeMarkDelivered("app_k", top)
    discard storeAck("app_k", top)
    check storeCursor("app_k").unacked == 0
    subscribe("app_k", old)
    check storeCursor("app_k").acked < top
    check storeCursor("app_k").unacked == 4

suite "dedup per feed":
  test "an old store is rebuilt: a stored article keeps its feed, a gone one still blocks every feed":
    check dbScalar("SELECT COUNT(*) FROM seen WHERE feed_url='" & OldFeed & "' AND url='" & OldFeed & "/kept'") == 1
    check dbScalar("SELECT COUNT(*) FROM seen WHERE feed_url='' AND url='" & OldFeed & "/gone'") == 1
    check ingestLinks("http://other.invalid/feed", [OldFeed & "/gone"]) == 0
    check ingestLinks(OldFeed, [OldFeed & "/kept"]) == 0
    check ingestLinks("http://other.invalid/feed", [OldFeed & "/kept"]) == 1

  test "the same article in a second feed (another url of the same site) is new there, once per feed":
    let a = "http://site.invalid/rss.xml"
    let b = "http://site.invalid/rss.rdf"
    subscribe("app_x", a)
    subscribe("app_y", b)
    let links = ["http://site.invalid/story1", "http://site.invalid/story2"]
    check ingestLinks(a, links) == 2
    check ingestLinks(b, links) == 2
    check ingestLinks(a, links) == 0
    check ingestLinks(b, links) == 0
    check storeArticles("app_y", 0, 1000).len == 2

suite "author and thumb_url":
  test "kept through ingest and pull; rows of the old store read as empty":
    let feed = "http://test.invalid/byline"
    subscribe("app_t", feed)
    discard storeIngest(@[FeedResult(url: feed, ok: true, items: @[FeedItem(link: feed & "/a", title: "a", feedUrl: feed,
                                     author: "Ann", imageUrl: "http://h/t.jpg", thumbUrl: "http://h/t-500.jpg",
                                     categories: @["Politik", "Welt"])])])
    let rows = storeArticles("app_t", 0, 10)
    check rows.len == 1 and rows[0].item.author == "Ann" and rows[0].item.thumbUrl == "http://h/t-500.jpg"
    check rows[0].item.categories == @["Politik", "Welt"]
    subscribe("app_t", OldFeed)
    var oldRows = 0
    for row in storeArticles("app_t", 0, 10):
      if row.item.feedUrl == OldFeed:
        inc oldRows
        check row.item.author == "" and row.item.thumbUrl == "" and row.item.categories.len == 0
    check oldRows == 1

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
