## Moduswechsel zur Laufzeit (Einstellungspanel): erst eigener Abruf (feedDaemon = never), dann Wechsel auf den
## lokalen Daemon. Die Artikel bleiben dieselben (kein Duplikat), der Status nennt danach den Daemon.
## feeddaemon.exe muss gebaut sein. Aufruf: nim c -r tests/t_switch.nim
import std/[json, os, strutils, tables]
import daemonclient, daemonharness, testserver
import ../[config, graph, poller]
import pollerenv

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

let root = getTempDir() / "myzel_switch_test_" & $getCurrentProcessId()
var routes = defaultRoutes()
routes["/a.rss"] = Route(status: 200, body: freshRss("a"), contentType: "application/rss+xml")
let port = startServer(routes)
let urlA = "http://127.0.0.1:" & $port & "/a.rss"
setupApp(root / "appdata", urlA)

var daemon = startDaemon(r"\\.\pipe\MyzelSwitchTest" & $getCurrentProcessId(), root / "data")
var w: Poller
try:
  for i in 0 ..< 50:
    if daemonCall(%*{"action": "ping"}).isOk: break
    sleep(100)
  w.startPoller(dbPath(), 15, 7, defaultParams(), daemonNever = true)
  var sources: seq[string]
  check waitFor(w, 30, sources, proc(): bool = articleCount() >= 2), "eigener Abruf liefert die Artikel"
  check hits("/a.rss") == 1, "ein eigener Abruf"
  sources.setLen(0)
  w.setDaemon(false, "", "", false)             # Panel: Feeddaemon "Automatisch"
  check waitFor(w, 30, sources, proc(): bool =
    for s in sources:
      if s.startsWith("Feed daemon active"): return true), "Link meldet nach dem Wechsel den Daemon"
  check waitFor(w, 20, sources, proc(): bool = hits("/a.rss") >= 2), "jetzt holt der Daemon die Feeds"
  discard waitFor(w, 3, sources, proc(): bool = false)
  check articleCount() == 2, "keine Duplikate nach dem Wechsel: " & $articleCount()
finally:
  w.stopPoller()
  discard stopDaemon(daemon)
  sleep(500)
  try: removeDir(root)
  except OSError: discard
if failures == 0: echo "all ok" else: quit(1)
