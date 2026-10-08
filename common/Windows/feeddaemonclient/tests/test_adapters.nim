## The per-program adapters (feedadapter plus the daemonfeed modules of Ambient, SpatialNews, DevFeed, PaperCut,
## NewsRiver) against a private feeddaemon.exe: real rows from feeds.db go through each program's conversion.
## The programs' modules are imported by relative path (they find their own siblings); FEEDDAEMON_EXE must name
## feeddaemon.exe when the test binary is built outside the repo.
import std/[os, times, strutils, tables]
import feedbackend, feedlink, feedsdb, feedadapter
import testserver, daemonharness
import ../../../../Ambient/Windows/src/daemonfeed as ambientFeed
import ../../../../SpatialNews/Windows/src/sn/daemonfeed as spatialFeed
import ../../../../SpatialNews/Windows/src/sn/feedparse as spatialParse
import ../../../../DevFeed/Windows/src/daemonfeed as devFeed
import ../../../../DevFeed/Windows/src/net/feedparse as devParse
import ../../../../PaperCut/Windows/src/daemonfeed as paperFeed
import ../../../../PaperCut/Windows/src/feed as paperParse
import ../../../../PaperCut/Windows/src/store as paperStore
import ../../../../NewsRiver/Windows/src/daemonfeed as riverFeed
import ../../../../NewsRiver/Windows/src/types as riverTypes

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

proc freshRss(tag: string): string =
  let stamp = now().utc.format("ddd, dd MMM yyyy HH:mm:ss") & " GMT"
  """<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>http://x.example/</link><description>d</description>""" &
  "<item><title>First story " & tag & "</title><link>http://x.example/" & tag & "/1</link><guid>" & tag & "1</guid><pubDate>" & stamp & "</pubDate><description>One sentence here. And another one follows.</description></item>" &
  "<item><title>Second story " & tag & "</title><link>http://x.example/" & tag & "/2</link><guid>" & tag & "2</guid><pubDate>" & stamp & "</pubDate><description>Two</description></item>" &
  "</channel></rss>"

var routes = defaultRoutes()
routes["/a.rss"] = Route(status: 200, body: freshRss("a"), contentType: "application/rss+xml")
let port = startServer(routes)
let urlA = "http://127.0.0.1:" & $port & "/a.rss"

let root = getTempDir() / "adapters_test_" & $getCurrentProcessId()
removeDir(root)
let workDir = root / "app"
createDir(workDir)
let pipe = r"\\.\pipe\AdaptersTest" & $getCurrentProcessId()
putEnv("FEEDDAEMON_PIPE", pipe)
putEnv("FEEDDAEMON_DATA", root / "data")

var last: LinkEvent
proc waitEvent(what: string, seconds: int, cond: proc(e: LinkEvent): bool): bool =
  for i in 0 ..< seconds * 10:
    while true:
      let r = linkPoll()
      if not r.ok: break
      last = r.event
      if cond(r.event): return true
    sleep(100)
  echo "TIMEOUT waiting for ", what, " (last status: ", last.status, ")"
  false

var daemon = startDaemon(pipe, root / "data")
try:
  startLink(LinkConfig(appId: "adaptertest", workDir: workDir, intervalMinutes: 15, maxAgeDays: 14, setting: dsAuto,
                       feeds: @[FeedEntry(url: urlA, name: "A", enabled: true)], hwnd: 0, msg: 0,
                       pingEveryMs: 500, statusEveryMs: 500))
  check waitEvent("daemon mode", 20, proc(e: LinkEvent): bool = e.modeChanged and e.mode == fmDaemon), "daemon mode"
  var upTo = 0'i64
  check waitEvent("articles", 20, proc(e: LinkEvent): bool =
    if e.newData: upTo = e.upTo
    e.newData), "newData"
  let db = workDir / "feeds.db"

  # feedadapter
  let (rows, lastRow) = drainDaemonRows(db, 0)
  check rows.len == 2 and lastRow == rows[^1].rowid, "drainDaemonRows"
  check drainDaemonRows(db, lastRow).rows.len == 0, "watermark"
  check rows[0].publishedRfc822.endsWith(" GMT") and rows[0].publishedRfc822.len > 20, "publishedRfc822: " & rows[0].publishedRfc822

  # Ambient
  let (items, lastA) = ambientFeed.readDaemonItems(0, getTime().toUnix, db)
  check items.len == 2 and lastA == lastRow, "Ambient items: " & $items.len
  check items[0].title.startsWith("First story") and items[0].publisher.len > 0 and items[0].url.startsWith("http://x.example/"),
        "Ambient headline fields"
  check items[0].summary.startsWith("One sentence here."), "Ambient summary: " & items[0].summary

  # SpatialNews: per feed, newest first, as RawItems
  let grouped = spatialFeed.groupRows(rows)
  check grouped.len == 1 and grouped[urlA].len == 2 and grouped[urlA][0].link.startsWith("http://x.example/"),
        "SpatialNews groupRows"

  # DevFeed: ParsedItems with the guid the own parser would use
  let dev = devFeed.groupByFeed(rows)
  check dev.len == 1 and dev[urlA].len == 2 and dev[urlA][0].guid.len > 0 and dev[urlA][0].published > 0,
        "DevFeed groupByFeed"

  # PaperCut: RawItems ranked per feed
  var names = initTable[string, string]()
  names[urlA] = "A"
  let paper = paperFeed.toRawItems(rows, names)
  check paper.len == 2 and paper[0].publisher == "A" and paper[0].feedSize == 2 and paper[1].feedRank == 1,
        "PaperCut toRawItems"

  # NewsRiver: Article with the id of the own parser (hash of the url)
  let art = riverFeed.toArticle(rows[0], riverTypes.FeedCfg(url: urlA, name: "A", category: "news"), getTime().toUnix)
  check art.id.len == 16 and art.publisher == "A" and art.category == "news" and art.title.startsWith("First story"),
        "NewsRiver toArticle"

  # PaperCut's direct path (no feedlink): register, hand the list over, read feeds.db, acknowledge
  putEnv("PAPERCUT_HOME", root / "papercut")
  let paperSettings = paperStore.Settings(feeds: @[paperStore.FeedSource(name: "PA", url: urlA)])
  var got = 0
  for i in 0 ..< 200:             # the daemon may still be delivering the backlog to the new app
    let r = paperFeed.daemonItems(paperSettings)
    got = r.items.len
    if got > 0: break
    check r.reason.len > 0, "PaperCut: no items must come with a reason"
    sleep(100)
  check got == 2, "PaperCut daemonItems after delivery: " & $got
  check paperFeed.daemonItems(paperStore.Settings(feedDaemon: "never", feeds: paperSettings.feeds)).reason == "Daemon abgeschaltet",
        "PaperCut feedDaemon=never"

  linkAck(upTo)
  check waitEvent("unacked 0", 20, proc(e: LinkEvent): bool = e.status.contains("0 unacknowledged")), "ack -> 0 unacknowledged"
finally:
  discard stopDaemon(daemon)
  stopLink()
  sleep(500)
  try: removeDir(root)
  except OSError: discard
if failures == 0: echo "all ok" else: quit(1)
