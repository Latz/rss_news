## The board against a private feeddaemon.exe: daemon mode delivers articles into feeds.db, they go through
## the normal merge, ack empties the daemon's queue; the feed list travels both ways. Build feeddaemon.exe first.
## Run: nim c -r --path:src --path:../../common/feedcore/src --path:../../common/Windows/winhttp/src tests/test_daemon.nim
import std/[json, os, times, strutils, tables]
import feedlink, feedbackend, daemonclient
import testserver, daemonharness
import model, config, store, daemonfeed, prepare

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

# --- the feed list adoption (no daemon needed)
block:
  var cfg = FeedsConfig(feeds: @[FeedDef(url: "http://a", name: "A", category: "X", enabled: true),
                                 FeedDef(url: "http://off", name: "Off", enabled: false)])
  check not adoptDaemonFeeds(cfg, @[FeedEntry(url: "http://a", name: "A", enabled: true)]), "same list: unchanged"
  check adoptDaemonFeeds(cfg, @[FeedEntry(url: "http://a", name: "", enabled: true), FeedEntry(url: "http://new", name: "N", enabled: true)]),
        "new feed adopted"
  check cfg.feeds.len == 3 and cfg.feeds[2].url == "http://new" and cfg.feeds[0].category == "X", "category kept, feed appended"
  check adoptDaemonFeeds(cfg, @[FeedEntry(url: "http://new", name: "N", enabled: true)]), "dropped feed switched off"
  check not cfg.feeds[0].enabled and not cfg.feeds[1].enabled and cfg.feeds[2].enabled, "only the daemon's feeds stay enabled"
  check toEntries(cfg).len == 3, "toEntries"
  check feedLines(@[FeedInfo(url: "http://a", name: "A", lastFetch: "2025-01-02T03:04:05Z", articles: 3, hasState: true,
                             httpStatus: 200, consecutiveErrors: 1)]).len == 1, "feed lines"

var routes = defaultRoutes()
routes["/a.rss"] = Route(status: 200, body: freshRss("a"), contentType: "application/rss+xml")
let port = startServer(routes)
let urlA = "http://127.0.0.1:" & $port & "/a.rss"

let root = getTempDir() / "newsboard_daemon_test_" & $getCurrentProcessId()
removeDir(root)
createDir(root / "appdata")
putEnv("APPDATA", root / "appdata")     # dataDir() -> <root>/appdata/newsboard
createDir(dataDir())
let pipe = r"\\.\pipe\NewsboardDaemonTest" & $getCurrentProcessId()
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
  var cfg = FeedsConfig(feeds: @[FeedDef(url: urlA, name: "Quelle A", enabled: true)])
  startLink(LinkConfig(appId: DaemonAppId, workDir: dataDir(), intervalMinutes: 15, maxAgeDays: 0, setting: dsAuto,
                       feeds: toEntries(cfg), hwnd: 0, msg: 0, statusEveryMs: 500))
  check waitEvent("daemon mode", 20, proc(e: LinkEvent): bool = e.modeChanged), "first event"
  check last.mode == fmDaemon and last.status.startsWith("Feed daemon active"), "daemon found: " & last.status
  check not linkBuiltinActive(), "no own fetching in daemon mode"
  var upTo = 0'i64
  check waitEvent("articles", 20, proc(e: LinkEvent): bool =
    if e.newData: upTo = e.upTo
    e.newData), "articles delivered"

  # what onFeedLink does with newData
  var board: seq[Headline]
  var seen = initTable[string, int64]()
  let (fresh, lastRowid) = readDaemonArticles(0)
  check fresh.len == 2 and lastRowid > 0, "two rows from feeds.db"
  check fresh[0].title.startsWith("First") and fresh[0].link.startsWith("http://x.example/a/") and fresh[0].feedUrl == urlA and
        fresh[0].publishedTime.toUnix > 0 and fresh[0].summary == "One", "row -> Headline"
  check mergeNew(board, fresh, seen, cfg).len == 2 and board[0].feedTitle == "Quelle A", "merged, named after feeds.json"
  check readDaemonArticles(lastRowid).headlines.len == 0, "nothing new after the watermark"
  # the same read on the worker thread (prepare.nim)
  proc prepared(after: int64, keep: int, path = daemonDbPath()): PrepOutcome =
    check prepareDaemonAsync(after, path, keep, 0, 0), "worker started"
    for i in 0 ..< 100:
      let r = pollPrepared()
      if r.ready: return r.outcome
      sleep(50)
    check false, "worker result did not arrive"
  let all = prepared(0, 0)
  check all.ok and all.headlines.len == 2 and all.lastRowid == lastRowid, "worker: all rows, same watermark"
  check all.headlines[0].publishedTime >= all.headlines[1].publishedTime, "worker: newest first"
  let kept = prepared(0, 1)
  check kept.ok and kept.headlines.len == 1 and kept.lastRowid == lastRowid, "worker: cut to the newest, watermark of everything read"
  let none = prepared(lastRowid, 10)
  check none.ok and none.headlines.len == 0 and none.lastRowid == lastRowid, "worker: nothing after the watermark"
  check not prepBusy(), "worker: idle again"

  linkAck(upTo)
  check waitEvent("ack", 20, proc(e: LinkEvent): bool = e.status.contains("0 unacknowledged")), "ack -> 0 unacknowledged"
  check hits("/a.rss") == 1, "only the daemon fetched"
  check not fileExists(dataDir() / "feedstate.json"), "no own fetch state"

  # subscribe / unsubscribe through the link
  linkSetFeeds(@[FeedEntry(url: urlA, name: "Quelle A", enabled: true), FeedEntry(url: "http://127.0.0.1:" & $port & "/b.rss", name: "B", enabled: true)])
  linkRequestInfo()
  check waitEvent("two feeds", 10, proc(e: LinkEvent): bool = e.infoValid and e.info.len == 2), "set_feeds took effect"
  linkRemoveFeed("http://127.0.0.1:" & $port & "/b.rss")
  linkRequestInfo()
  check waitEvent("one feed", 10, proc(e: LinkEvent): bool = e.infoValid and e.info.len == 1), "unsubscribe took effect"
finally:
  discard stopDaemon(daemon)
  stopLink()
  sleep(500)
  try: removeDir(root)
  except OSError: discard
if failures == 0: echo "all ok" else: quit(1)
