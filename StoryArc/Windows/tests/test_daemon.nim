## StoryArc against a private feeddaemon.exe: daemon mode delivers articles into feeds.db, they are merged into the
## article list, ack empties the daemon's queue, the feed list travels both ways, `feedDaemon=never` keeps it off.
## Build feeddaemon.exe first. Run: nim c -r tests/test_daemon.nim   (from StoryArc/Windows)
import std/[json, os, times, strutils, sets, hashes, tables]
import feedlink, feedbackend, daemonclient, feedsdb
import testserver, daemonharness
import model, store, daemonfeed

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

proc freshRss(tag: string): string =
  let stamp = now().utc.format("ddd, dd MMM yyyy HH:mm:ss") & " GMT"
  """<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>http://x.example/</link><description>d</description>""" &
  "<item><title>First " & tag & "</title><link>http://x.example/" & tag & "/1</link><guid>" & tag & "1</guid><pubDate>" & stamp & "</pubDate><description>One</description></item>" &
  "<item><title>Second " & tag & "</title><link>http://x.example/" & tag & "/2</link><guid>" & tag & "2</guid><pubDate>" & stamp & "</pubDate><description>Two</description></item>" &
  "</channel></rss>"

let root = getTempDir() / "storyarc_daemon_test_" & $getCurrentProcessId()
removeDir(root)
createDir(root / "app")
putEnv("STORYARC_DIR", root / "app")     # appDir() -> feeds.txt / feeds.db / articles.tsv live here

# --- pure logic (no daemon needed)
block:
  var urls = @["http://a", "http://b"]
  check feedIndex(urls, "http://b") == 1, "known feed keeps its index"
  check feedIndex(urls, "http://new") == 2 and urls.len == 3, "unknown feed appended"
  check feedIndex(urls, "http://new") == 2 and urls.len == 3, "appended once"
  check toEntries(urls).len == 3 and toEntries(urls)[0].enabled, "toEntries"
  check not adoptDaemonFeeds(urls, @[FeedEntry(url: "http://a", enabled: true)]), "same list: unchanged"
  check adoptDaemonFeeds(urls, @[FeedEntry(url: "http://c", enabled: true), FeedEntry(url: "http://off", enabled: false)]) and
        urls == @["http://a", "http://b", "http://new", "http://c"], "enabled feed adopted, disabled one not, nothing removed"
  let a = toArticle(DbArticle(url: "http://x/1", title: "T", summary: "S", feedUrl: "http://b", publishedAt: 100, fetchedAt: 200), urls)
  check a.ts == 100 and a.feed == 1 and a.link == "http://x/1" and a.snippet == "S" and a.parent == -1, "row -> Article"
  check toArticle(DbArticle(url: "u", title: "T", feedUrl: "http://a", fetchedAt: 200), urls).ts == 200, "no pubDate: fetched_at"
  var arts: seq[Article]
  var seen: HashSet[Hash]
  check mergeDaemonRows(root / "missing.db", 7, arts, seen, urls) == (0, 7'i64), "missing db reads as no articles"

# --- feeds.txt: the daemon switch and the saved list
block:
  check not feedDaemonNever(), "no feeds.txt: auto"
  saveFeeds(@["http://a", "http://b"], false)
  check not feedDaemonNever() and loadFeeds() == @["http://a", "http://b"], "saved list round-trips"
  saveFeeds(@["http://a"], true)
  check feedDaemonNever() and loadFeeds() == @["http://a"], "feedDaemon=never survives a save, stays a comment"
  writeFile(appDir() / "feeds.txt", "# feedDaemon = never\nhttp://z\n")
  check feedDaemonNever() and loadFeeds() == @["http://z"], "spaces around = are fine"
  removeFile(appDir() / "feeds.txt")

var routes = defaultRoutes()
routes["/a.rss"] = Route(status: 200, body: freshRss("a"), contentType: "application/rss+xml")
let port = startServer(routes)
let urlA = "http://127.0.0.1:" & $port & "/a.rss"
let urlB = "http://127.0.0.1:" & $port & "/b.rss"

let pipe = r"\\.\pipe\StoryArcDaemonTest" & $getCurrentProcessId()

var last: LinkEvent
proc waitEvent(what: string, seconds: int, cond: proc(event: LinkEvent): bool): bool =
  for i in 0 ..< seconds * 10:
    while true:
      let polled = linkPoll()
      if not polled.ok: break
      last = polled.event
      if cond(polled.event): return true
    sleep(100)
  echo "TIMEOUT waiting for ", what, " (last status: ", last.status, ")"
  false

var daemon = startDaemon(pipe, root / "data")
try:
  for i in 0 ..< 50:
    if daemonCall(%*{"action": "ping"}).isOk: break
    sleep(100)
  var feedUrls = @[urlA]
  startLink(LinkConfig(appId: DaemonAppId, workDir: appDir(), intervalMinutes: 15, maxAgeDays: 0, setting: dsAuto,
                       feeds: toEntries(feedUrls), hwnd: 0, msg: 0, statusEveryMs: 500))
  check waitEvent("daemon mode", 20, proc(e: LinkEvent): bool = e.modeChanged), "first event"
  check last.mode == fmDaemon and last.status.startsWith("Feed daemon active"), "daemon found: " & last.status
  check not linkBuiltinActive(), "no own fetching in daemon mode"
  var upTo = 0'i64
  check waitEvent("articles", 20, proc(e: LinkEvent): bool =
    if e.newData: upTo = e.upTo
    e.newData), "articles delivered"

  # what onFeedLink does with newData
  var arts: seq[Article]
  var seen: HashSet[Hash]
  let (added, lastRowid) = mergeDaemonRows(daemonDbPath(), 0, arts, seen, feedUrls)
  check added == 2 and lastRowid > 0, "two rows from feeds.db"
  check arts[0].title.startsWith("First") and arts[0].link.startsWith("http://x.example/a/") and arts[0].feed == 0 and
        arts[0].ts > 0 and arts[0].snippet == "One", "row -> Article"
  check mergeDaemonRows(daemonDbPath(), 0, arts, seen, feedUrls).added == 0 and arts.len == 2, "known links are not added twice"
  check mergeDaemonRows(daemonDbPath(), lastRowid, arts, seen, feedUrls) == (0, lastRowid), "nothing new after the watermark"
  saveArticles(arts)
  check loadArticles().len == 2, "articles.tsv written"
  linkAck(upTo)
  check waitEvent("ack", 20, proc(e: LinkEvent): bool = e.status.contains("0 unacknowledged")), "ack -> 0 unacknowledged"
  check hits("/a.rss") == 1, "only the daemon fetched"

  # subscribe / unsubscribe through the link
  linkSetFeeds(@[FeedEntry(url: urlA, enabled: true), FeedEntry(url: urlB, enabled: true)])
  linkRequestInfo()
  check waitEvent("two feeds", 10, proc(e: LinkEvent): bool = e.infoValid and e.info.len == 2), "set_feeds took effect"
  linkRemoveFeed(urlB)
  linkRequestInfo()
  check waitEvent("one feed", 10, proc(e: LinkEvent): bool = e.infoValid and e.info.len == 1), "unsubscribe took effect"
finally:
  discard stopDaemon(daemon)
  stopLink()
  sleep(500)
  try: removeDir(root)
  except OSError: discard
if failures == 0: echo "all ok" else: quit(1)
