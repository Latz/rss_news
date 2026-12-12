## feedlink (the thread runner) and feedsdb (the feeds.db reader) against a private feeddaemon.exe.
## One flow in one process: no daemon -> builtin; daemon appears -> daemon mode, articles in feeds.db, ack; daemon stops -> builtin.
import std/[json, os, times, strutils, tables]
import daemonclient, feedbackend, feedlink, feedsdb
import testserver, daemonharness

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

var routes = defaultRoutes()
routes["/a.rss"] = Route(status: 200, body: freshRss("a"), contentType: "application/rss+xml")
let port = startServer(routes)
let urlA = "http://127.0.0.1:" & $port & "/a.rss"

let root = getTempDir() / "feedlink_test_" & $getCurrentProcessId()
removeDir(root)
let workDir = root / "app"
createDir(workDir)
let pipe = r"\\.\pipe\FeedLinkTest" & $getCurrentProcessId()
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

startLink(LinkConfig(appId: "linktest", workDir: workDir, intervalMinutes: 0,   # 0: no interval is sent, the daemon decides maxAgeDays: 14, setting: dsAuto,
                     feeds: @[FeedEntry(url: urlA, name: "A", enabled: true)], hwnd: 0, msg: 0,
                     pingEveryMs: 500, statusEveryMs: 500))
check waitEvent("first event", 10, proc(event: LinkEvent): bool = event.modeChanged), "first event"
check last.mode == fmBuiltin and last.status == "Built-in fetching (daemon not found)", "builtin text: " & last.status
check linkBuiltinActive(), "builtin fetching allowed"
check not last.noticeIsNews, "the start notice only repeats the status: " & last.notice

var daemon = startDaemon(pipe, root / "data")
try:
  check waitEvent("switch to daemon", 20, proc(e: LinkEvent): bool = e.modeChanged and e.mode == fmDaemon), "daemon appears"
  check last.notice.contains("found"), "notice: " & last.notice
  check last.noticeIsNews, "a switch is worth showing next to the status"
  check not linkBuiltinActive(), "builtin fetching stopped"
  check readFile(root / "data" / "registry.json").contains("\"interval_minutes\": 15"), "the daemon chose its default interval"
  var upTo = 0'i64
  check waitEvent("articles", 20, proc(e: LinkEvent): bool =
    if e.newData: upTo = e.upTo
    e.newData), "newData event"
  let rows = readArticles(workDir / "feeds.db", 0)
  check rows.len == 2 and rows[0].feedUrl == urlA and rows[0].title.startsWith("First") and rows[0].publishedAt > 0,
        "feeds.db rows readable via winsqlite3 (" & $rows.len & ")"
  check readArticles(workDir / "feeds.db", rows[^1].rowid).len == 0, "rowid watermark"
  check readArticles(workDir / "missing.db", 0).len == 0, "missing DB reads as empty"
  linkAck(upTo)
  check waitEvent("unacked 0", 20, proc(e: LinkEvent): bool = e.status.contains("0 unacknowledged")), "ack -> 0 unacknowledged"
  linkRequestInfo()
  check waitEvent("feed info", 10, proc(e: LinkEvent): bool = e.infoValid), "info event"
  check last.info.len == 1 and last.info[0].url == urlA and last.info[0].lastFetch.len > 0 and last.info[0].hasState, "per-feed info"
  linkRequestLog(0)
  check waitEvent("log", 10, proc(e: LinkEvent): bool = e.logValid), "log event"
  check last.log.error.len == 0 and last.log.lines.len > 0 and last.log.last > 0, "daemon log lines: " & last.log.error
  linkAddFeed("http://127.0.0.1:" & $port & "/b.rss", "B")
  linkRequestInfo()
  check waitEvent("feed info 2", 10, proc(e: LinkEvent): bool = e.infoValid and e.info.len == 2), "subscribe via link"

  check stopDaemon(daemon), "daemon stops"
  linkRefresh()
  check waitEvent("fallback", 30, proc(e: LinkEvent): bool = e.modeChanged and e.mode == fmBuiltin), "fallback event"
  check last.notice.contains("no longer reachable") and linkBuiltinActive(), "fallback: " & last.notice
finally:
  discard stopDaemon(daemon)
  stopLink()
  sleep(500)
  try: removeDir(root)
  except OSError: discard
if failures == 0: echo "all ok" else: quit(1)
