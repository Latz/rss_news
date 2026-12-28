## The worker in both modes, end to end (needs feeddaemon.exe, see feeddaemonclient/tests/daemonharness.nim).
## The worker keeps its channels in globals, so each scenario runs in its own process: this program starts itself.
##   builtin  no daemon -> "Built-in fetching", own fetch writes the articles (feedstate.json appears)
##   daemon   daemon -> "Feed daemon active", articles appear without own fetch, ack brings unacked to 0,
##            daemon stops -> fallback to the builtin fetch
import std/[json, os, strutils, times, tables, osproc]
import ../../common/src/[worker, model]
import winim/lean
import daemonclient
import testserver, daemonharness

proc freshRss(tag: string): string =
  let stamp = now().utc.format("ddd, dd MMM yyyy HH:mm:ss") & " GMT"
  """<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>http://x.example/</link><description>d</description>""" &
  "<item><title>First " & tag & "</title><link>http://x.example/" & tag & "/1</link><guid>" & tag & "1</guid><pubDate>" & stamp & "</pubDate><description>One</description></item>" &
  "<item><title>Second " & tag & "</title><link>http://x.example/" & tag & "/2</link><guid>" & tag & "2</guid><pubDate>" & stamp & "</pubDate><description>Two</description></item>" &
  "</channel></rss>"

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

var
  lastStatus = ""
  points = 0

proc pump() =
  while true:
    let event = pollUi()
    if not event.ok: break
    case event.msg.kind
    of umStatus: lastStatus = event.msg.text
    of umPoints:
      if event.msg.replace: points = event.msg.points.len else: points += event.msg.points.len
    else: discard

proc waitFor(what: string, seconds: int, cond: proc(): bool): bool =
  for i in 0 ..< seconds * 10:
    pump()
    if cond(): return true
    sleep(100)
  echo "TIMEOUT waiting for ", what, " (status: ", lastStatus, ", points: ", points, ")"
  false

proc scenario(name: string) =
  var routes = defaultRoutes()
  routes["/a.rss"] = Route(status: 200, body: freshRss("a"), contentType: "application/rss+xml")
  let port = startServer(routes)
  let root = getTempDir() / ("echochamber_modes_" & name & "_" & $getCurrentProcessId())
  removeDir(root)
  createDir(root / "app")
  putEnv("ECHOCHAMBER_DATA", root / "app")
  writeFile(root / "app" / "feeds.json", $ %*{"feeds": [{"url": "http://127.0.0.1:" & $port & "/a.rss", "name": "A", "enabled": true}]})
  let pipe = r"\\.\pipe\EchoChamberModes" & $getCurrentProcessId()
  putEnv("FEEDDAEMON_PIPE", pipe)
  putEnv("FEEDDAEMON_DATA", root / "data")
  let own = root / "app" / "feedstate.json"
  var daemon: PROCESS_INFORMATION
  try:
    if name == "builtin":
      startWorker()
      check waitFor("builtin articles", 30, proc(): bool = points >= 2), "builtin: articles via own fetch"
      check lastStatus.contains("Built-in fetching (daemon not found)"), "builtin: status names the way: " & lastStatus
      check fileExists(own), "builtin: feedstate.json written by the own fetch"
      check hits("/a.rss") == 1, "builtin: fetched once"
    else:
      daemon = startDaemon(pipe, root / "data")
      for i in 0 ..< 50:
        if daemonCall(%*{"action": "ping"}).isOk: break
        sleep(100)
      startWorker()
      check waitFor("daemon articles", 30, proc(): bool = points >= 2 and lastStatus.contains("0 unacknowledged")),
            "daemon: articles from the DB, acknowledged"
      check lastStatus.contains("Feed daemon active"), "daemon: status names the way: " & lastStatus
      check not fileExists(own), "daemon: no own fetch (no feedstate.json)"
      check hits("/a.rss") == 1, "daemon: fetched once, by the daemon"
      var unacked = -1
      # the ack reaches the daemon asynchronously: poll its status instead of reading it once
      check waitFor("daemon unacked 0", 5, proc(): bool =
              for app in daemonCall(%*{"action": "status", "app_id": "echochamber"}){"apps"}:
                unacked = app{"unacked"}.getInt()
              unacked == 0),
            "daemon: status says unacked 0 after ack (" & $unacked & ")"

      # daemon vanishes: the refresh fails, the follow-up status polls fail twice -> builtin fetch
      check stopDaemon(daemon), "daemon stops"
      sendCmd(Cmd(kind: ckRefresh))
      check waitFor("fallback", 60, proc(): bool = lastStatus.contains("Built-in fetching (daemon no longer reachable)")),
            "fallback to the builtin mode"
      check waitFor("own fetch after fallback", 30, proc(): bool = fileExists(own)), "fallback: own fetch runs"
  finally:
    stopWorker()
    sleep(1500)                      # the worker is not joined; give it time to close the DB
    try: removeDir(root)
    except OSError: discard          # leftover temp files are harmless
  if failures > 0: quit(1)
  echo name, ": ok"

if paramCount() == 0:
  for n in ["builtin", "daemon"]:
    # nimqc:ignore(sink/exec-shell) reason="own executable path and fixed mode names"
    if execShellCmd("\"" & getAppFilename() & "\" " & n) != 0: failures += 1
  if failures > 0: quit(1)
else:
  scenario(paramStr(1))
