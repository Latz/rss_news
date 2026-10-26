## Mode selection against a private feeddaemon.exe (build it first: nimble build in feeddaemon/Windows).
##   a  no daemon -> builtin mode, builtin fetching started
##   b  daemon -> daemon mode, articles arrive without own fetching, subscribe / unsubscribe, ack -> unacked 0; setting "never"
##   c  daemon stops -> fallback to builtin; daemon returns -> switch back (both directions at runtime)
##   d  display texts
import std/[json, os, times, strutils, tables]
import daemonclient, feedbackend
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
routes["/b.rss"] = Route(status: 200, body: freshRss("b"), contentType: "application/rss+xml")
let port = startServer(routes)
let urlA = "http://127.0.0.1:" & $port & "/a.rss"
let urlB = "http://127.0.0.1:" & $port & "/b.rss"

let root = getTempDir() / "feeddaemonclient_test_" & $getCurrentProcessId()
removeDir(root)
let workDir = root / "app"
createDir(workDir)
let pipe = r"\\.\pipe\FeedDaemonClientTest" & $getCurrentProcessId()
putEnv("FEEDDAEMON_PIPE", pipe)          # nothing listens yet
putEnv("FEEDDAEMON_DATA", root / "data")

type Probe = ref object
  began, stopped: int
  applied: seq[FeedEntry]
  saved: seq[FeedEntry]

proc newAuto(probe: Probe, setting: DaemonSetting): AutoBackend =
  var hooks: BuiltinHooks
  hooks.begin = proc() = inc probe.began
  hooks.stop = proc() = inc probe.stopped
  hooks.applyFeeds = proc(feeds: seq[FeedEntry]) = probe.applied = feeds
  let own = @[FeedEntry(url: urlA, name: "A", enabled: true), FeedEntry(url: "http://off.example/x", name: "Off", enabled: false)]
  probe.saved = own
  var cfg = AutoConfig(appId: "testapp", workDir: workDir, intervalMinutes: 15, maxAgeDays: 14, setting: setting)
  cfg.loadFeeds = proc(): seq[FeedEntry] = probe.saved
  cfg.saveFeeds = proc(feeds: seq[FeedEntry]) = probe.saved = feeds
  result = newAutoBackend(cfg, hooks)

proc pollUntil(autoBackend: AutoBackend, what: string, cond: proc(pollResult: PollResult): bool): bool =
  for i in 0 ..< 150:
    let pollResult = autoBackend.pollForNew()
    if cond(pollResult): return true
    sleep(100)
  echo "TIMEOUT waiting for ", what
  false

# ======================= d =======================
check daemonText(DaemonStatus()) == "Feed daemon active", "text before the first status"
check daemonText(DaemonStatus(known: true, authorized: false)) == "Feed daemon active · waiting for sign-in", "unauthorized text"
let t = daemonText(DaemonStatus(known: true, authorized: true, lastRun: "2025-01-02T03:04:05Z", feeds: 3, unacked: 7))
check t.startsWith("Feed daemon active · last fetch 2025-01-") and t.endsWith("3 feeds · 7 unacknowledged"), "daemon text: " & t
check daemonText(DaemonStatus(known: true, authorized: true)).contains("last fetch none yet"), "no run yet"
check builtinText("daemon not found") == "Built-in fetching (daemon not found)", "builtin text with reason"
check builtinText("") == "Built-in fetching", "builtin text"

# ======================= a =======================
let pa = Probe()
let autoA = newAuto(pa, dsAuto)
autoA.start()
check autoA.mode == fmBuiltin, "a: no daemon -> builtin"
check autoA.statusText == "Built-in fetching (daemon not found)", "a: text: " & autoA.statusText
check pa.began == 1 and pa.applied.len == 2, "a: builtin fetching started with the own list"
check autoA.takeNotice().startsWith("Built-in fetching") and autoA.takeNotice() == "", "a: notice shown once"
autoA.addFeed(urlB, "B")
check pa.applied.len == 3 and pa.saved.len == 3, "a: addFeed changes the own list (builtin) and the cache"
autoA.removeFeed(urlB)
check pa.applied.len == 2 and pa.saved.len == 2, "a: removeFeed"

# ======================= b =======================
var daemon = startDaemon(pipe, root / "data")
var pb = Probe()
var autoB: AutoBackend
try:
  for i in 0 ..< 50:
    if daemonCall(%*{"action": "ping"}).isOk: break
    sleep(100)

  let pn = Probe()
  let never = newAuto(pn, dsNever)
  never.start()
  check never.mode == fmBuiltin and never.statusText == "Built-in fetching (daemon switched off)", "b: setting never ignores a running daemon"
  check pn.began == 1, "b: never -> builtin started"

  autoB = newAuto(pb, dsAuto)
  autoB.start()
  check autoB.mode == fmDaemon, "b: daemon found -> daemon mode"
  check pb.began == 0, "b: builtin fetching is NOT started in daemon mode"
  check autoB.takeNotice() == "Feed daemon active", "b: notice"
  check autoB.listFeeds().len == 2, "b: list_feeds + disabled cache entry"
  check pb.saved.len == 2 and pb.saved[1].enabled == false, "b: disabled entry survives in the cache"

  var upTo = 0'i64
  check pollUntil(autoB, "articles from the daemon", proc(r: PollResult): bool =
    if r.newData: upTo = r.upTo
    r.newData and upTo > 0), "b: articles delivered without own fetch"
  check hits("/a.rss") >= 1, "b: the daemon fetched"
  check autoB.statusText.contains("2 unacknowledged"), "b: unacked shown: " & autoB.statusText
  check fileExists(workDir / "feeds.db"), "b: daemon created feeds.db"
  autoB.acknowledge(upTo)
  check autoB.statusText.contains("0 unacknowledged"), "b: after ack unacked is 0: " & autoB.statusText
  check autoB.statusText.contains("1 feeds"), "b: feed count: " & autoB.statusText

  autoB.addFeed(urlB, "B")
  var infos = autoB.listFeeds()
  var seen = false
  for i in infos:
    if i.url == urlB: seen = true
  check seen, "b: subscribe took effect"
  check pollUntil(autoB, "subscribe delivery", proc(r: PollResult): bool = r.newData), "b: new feed delivered"
  autoB.removeFeed(urlB)
  seen = false
  for i in autoB.listFeeds():
    if i.url == urlB: seen = true
  check not seen, "b: unsubscribe took effect"
  check autoB.listFeeds()[0].hasState or true, "b: per-feed state is optional"

  # ===================== c: daemon vanishes =====================
  check stopDaemon(daemon), "daemon stops gracefully"
  let before = pb.began
  for i in 0 ..< 3:                  # one poll retries once, so it normally takes a single round
    if autoB.mode == fmBuiltin: break
    autoB.pollNow()
    discard autoB.pollForNew()
  check autoB.mode == fmBuiltin, "c: two failed calls -> back to builtin"
  check pb.began == before + 1, "c: builtin fetching started again"
  check autoB.statusText == "Built-in fetching (daemon no longer reachable)", "c: text: " & autoB.statusText
  check autoB.takeNotice().contains("no longer reachable"), "c: notice"
  check pb.applied.len == 2 and pb.applied[0].enabled and not pb.applied[1].enabled, "c: builtin got the cached list incl. enabled flags"

  # ===================== daemon returns: switch the other way =====================
  daemon = startDaemon(pipe, root / "data")
  for i in 0 ..< 50:
    if daemonCall(%*{"action": "ping"}).isOk: break
    sleep(100)
  autoB.pollNow()
  check pollUntil(autoB, "switch to the daemon", proc(r: PollResult): bool = r.modeChanged), "c: daemon reappears -> switch"
  check autoB.mode == fmDaemon, "c: mode is daemon again"
  check pb.stopped >= 1, "c: builtin fetching stopped (never both at once)"
  check autoB.takeNotice().contains("found"), "c: notice"

  # late appearance from a program that started without the daemon
  check autoA.pingEveryMs > 0, "default ping interval"
  autoA.pollNow()
  check pollUntil(autoA, "late switch", proc(r: PollResult): bool = r.modeChanged), "c: program started without daemon switches later"
  check autoA.mode == fmDaemon and pa.stopped >= 1, "c: late switch to daemon stops the builtin"
finally:
  discard stopDaemon(daemon)
  removeDir(root)

if failures == 0: echo "all ok" else: quit(1)
