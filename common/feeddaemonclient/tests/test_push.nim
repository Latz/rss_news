## Push: with a very long status interval the link still learns about new articles right after the daemon
## delivered them (the daemon's notification event wakes the link thread), not at the next timed poll.
import std/[os, times, monotimes, strutils, tables, json]
import daemonclient, feedbackend, feedlink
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
  "</channel></rss>"

var routes = defaultRoutes()
routes["/a.rss"] = Route(status: 200, body: freshRss("a"), contentType: "application/rss+xml")
routes["/b.rss"] = Route(status: 200, body: freshRss("b"), contentType: "application/rss+xml")
let port = startServer(routes)
let urlA = "http://127.0.0.1:" & $port & "/a.rss"
let urlB = "http://127.0.0.1:" & $port & "/b.rss"

let root = getTempDir() / "feedpush_test_" & $getCurrentProcessId()
removeDir(root)
let workDir = root / "app"
createDir(workDir)
let pipe = r"\\.\pipe\FeedPushTest" & $getCurrentProcessId()

var last: LinkEvent
proc waitEvent(what: string, seconds: int, cond: proc(event: LinkEvent): bool): bool =
  for i in 0 ..< seconds * 100:
    while true:
      let polled = linkPoll()
      if not polled.ok: break
      last = polled.event
      if cond(polled.event): return true
    sleep(10)
  echo "TIMEOUT waiting for ", what, " (last status: ", last.status, ")"
  false

var daemon = startDaemon(pipe, root / "data")
try:
  # status polls only every 10 min; the follow-ups after a subscribe (3 s / 10 s / 30 s) are the only other trigger
  startLink(LinkConfig(appId: "pushtest", workDir: workDir, intervalMinutes: 15, maxAgeDays: 14, setting: dsAuto,
                       feeds: @[FeedEntry(url: urlA, name: "A", enabled: true)], hwnd: 0, msg: 0,
                       pingEveryMs: 500, statusEveryMs: 600_000))
  check waitEvent("daemon mode", 20, proc(e: LinkEvent): bool = e.modeChanged and e.mode == fmDaemon), "daemon found"
  var upTo = 0'i64
  check waitEvent("first articles", 20, proc(e: LinkEvent): bool =
    if e.newData: upTo = e.upTo
    e.newData), "first articles"
  linkAck(upTo)
  sleep(500)
  linkAddFeed(urlB, "B")
  # when did the daemon deliver? (the fetch itself takes a while, so measure from the delivery, not from the subscribe)
  var tDelivered = getMonoTime()
  var delivered = false
  for i in 0 ..< 1500:
    let st = daemonCall(%*{"action": "status", "app_id": "pushtest"})
    if st.isOk and st["apps"].len > 0 and st["apps"][0]{"delivered_up_to"}.getBiggestInt() > upTo:
      tDelivered = getMonoTime()
      delivered = true
      break
    sleep(10)
  check delivered, "the daemon delivered the new feed's articles"
  check waitEvent("pushed articles", 20, proc(e: LinkEvent): bool = e.newData), "articles of the new feed arrive"
  let lag = (getMonoTime() - tDelivered).inMilliseconds
  check lag < 1500, "the link noticed the delivery through push, not a timed poll (lag " & $lag & " ms)"
finally:
  discard stopDaemon(daemon)
  stopLink()
  sleep(500)
  try: removeDir(root)
  except OSError: discard
if failures == 0: echo "all ok" else: quit(1)
