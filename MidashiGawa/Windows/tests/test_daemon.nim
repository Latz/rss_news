## The ticker against a private feeddaemon.exe: daemon mode delivers articles into feeds.db, they land in the
## per-feed cache, ack empties the daemon's queue; the feed list and the Status column follow the daemon.
## Build feeddaemon.exe first. Run from this directory: nim c -r test_daemon.nim
import std/[json, os, times, strutils, tables]
import feedlink, feedbackend, daemonclient, feedsdb
import testserver, daemonharness
import midashigawa/[config, daemonfeed]
import feedcore/types as core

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

# --- feed list, status text and cache merge (no daemon needed)
block:
  var feeds = @[newFeed("http://a", "A"), newFeed("http://off")]
  feeds[1].enabled = false
  check not adoptDaemonFeeds(feeds, @[FeedEntry(url: "http://a", name: "A", enabled: true)]), "same list: unchanged"
  check adoptDaemonFeeds(feeds, @[FeedEntry(url: "http://new", name: "N", enabled: true)]), "list changed"
  check feeds.len == 3 and feeds[2].url == "http://new" and feeds[2].customName == "N" and not feeds[0].enabled, "new feed added, dropped one off"
  check statusText(FeedInfo(url: "u", lastFetch: "2025-01-01T00:00:00Z", hasState: true, httpStatus: 200)) == "OK", "status OK"
  check statusText(FeedInfo(url: "u", lastFetch: "2025-01-01T00:00:00Z", hasState: true, httpStatus: 500, consecutiveErrors: 3)) ==
        "HTTP 500 (3 errors)", "status error"
  check statusText(FeedInfo(url: "u", hasState: true, disabled: true)) == "disabled", "status disabled"
  check statusText(FeedInfo(url: "u")) == "waiting", "status before the first fetch"
  check applyInfo(feeds, @[FeedInfo(url: "http://new", lastFetch: "2025-01-01T00:00:00Z")]) and feeds[2].lastStatus == "OK", "applyInfo"
  var cache: Table[string, seq[core.FeedItem]]
  let rows = @[DbArticle(rowid: 1, feedUrl: "http://a", title: "Old", url: "http://x/1", publishedAt: 1000),
               DbArticle(rowid: 2, feedUrl: "http://a", title: "New", url: "http://x/2", publishedAt: 2000),
               DbArticle(rowid: 3, feedUrl: "http://a", title: "Newest", url: "http://x/3", publishedAt: 3000)]
  check mergeDaemonItems(cache, rows, 2) == 3, "three new rows"
  check cache["http://a"].len == 2 and cache["http://a"][0].title == "Newest", "newest first, capped to maxItemsPerFeed"
  check mergeDaemonItems(cache, rows, 5) == 1, "only the capped-away row is new again"

var routes = defaultRoutes()
routes["/a.rss"] = Route(status: 200, body: freshRss("a"), contentType: "application/rss+xml")
let port = startServer(routes)
let urlA = "http://127.0.0.1:" & $port & "/a.rss"

let root = getTempDir() / "midashigawa_daemon_test_" & $getCurrentProcessId()
removeDir(root)
createDir(root / "appdata")
putEnv("APPDATA", root / "appdata")     # configFile() -> <root>/appdata/midashigawa/config.json
createDir(daemonWorkDir())
let pipe = r"\\.\pipe\MidashiDaemonTest" & $getCurrentProcessId()
putEnv("FEEDDAEMON_PIPE", pipe)
putEnv("FEEDDAEMON_DATA", root / "data")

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
  var feeds = @[newFeed(urlA, "Quelle A")]
  startLink(LinkConfig(appId: DaemonAppId, workDir: daemonWorkDir(), intervalMinutes: 15, maxAgeDays: 0, setting: dsAuto,
                       feeds: toEntries(feeds), hwnd: 0, msg: 0, statusEveryMs: 500))
  check waitEvent("daemon mode", 20, proc(e: LinkEvent): bool = e.modeChanged), "first event"
  check last.mode == fmDaemon and last.status.startsWith("Feed daemon active"), "daemon found: " & last.status
  check not linkBuiltinActive(), "no own fetching in daemon mode"
  var upTo = 0'i64
  check waitEvent("articles", 20, proc(e: LinkEvent): bool =
    if e.newData: upTo = e.upTo
    e.newData), "articles delivered"
  var cache: Table[string, seq[core.FeedItem]]
  let (rows, lastRowid) = readDaemonRows(0)
  check rows.len == 2 and lastRowid > 0, "two rows from feeds.db"
  check mergeDaemonItems(cache, rows, 10) == 2 and cache[urlA][0].title.startsWith("First") and cache[urlA][0].publishedTime.toUnix > 0,
        "rows in the per-feed cache"
  linkAck(upTo)
  check waitEvent("ack", 20, proc(e: LinkEvent): bool = e.status.contains("0 unacknowledged")), "ack -> 0 unacknowledged"
  check hits("/a.rss") == 1, "only the daemon fetched"
  check not fileExists(daemonWorkDir() / "feedstate.json"), "no own fetch state"

  linkRequestInfo()
  check waitEvent("info", 10, proc(e: LinkEvent): bool = e.infoValid), "feed info"
  check applyInfo(feeds, last.info) and feeds[0].lastStatus == "OK", "Status column from the daemon"
finally:
  discard stopDaemon(daemon)
  stopLink()
  sleep(500)
  try: removeDir(root)
  except OSError: discard
if failures == 0: echo "all ok" else: quit(1)
