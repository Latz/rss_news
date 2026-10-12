## Myzel-Reader gegen einen privaten feeddaemon.exe: im Daemonmodus holt der Daemon die Feeds,
## die Artikel landen ueber den Link in myzel.db, der eigene Abruf bleibt aus.
## feeddaemon.exe muss gebaut sein (rss_news/feeddaemon/Windows). Aufruf: nim c -r tests/t_daemon.nim
import std/[json, os, strutils, tables]
import daemonclient, daemonharness, testserver
import ../[config, graph, poller]
import pollerenv

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

let root = getTempDir() / "myzel_daemon_test_" & $getCurrentProcessId()
var routes = defaultRoutes()
routes["/a.rss"] = Route(status: 200, body: freshRss("a"), contentType: "application/rss+xml")
let port = startServer(routes)
let urlA = "http://127.0.0.1:" & $port & "/a.rss"
setupApp(root / "appdata", urlA)

var daemon = startDaemon(r"\\.\pipe\MyzelDaemonTest" & $getCurrentProcessId(), root / "data")
var w: Poller
try:
  for i in 0 ..< 50:
    if daemonCall(%*{"action": "ping"}).isOk: break
    sleep(100)
  w.startPoller(dbPath(), 15, 7, defaultParams())
  var sources: seq[string]
  check waitFor(w, 30, sources, proc(): bool = articleCount() >= 2), "Artikel kommen ueber den Daemon in myzel.db an"
  check articleCount() == 2, "genau zwei Artikel, keine Duplikate"
  check hits("/a.rss") == 1, "nur der Daemon hat abgerufen"
  var daemonSeen = false
  discard waitFor(w, 5, sources, proc(): bool = false)
  for s in sources:
    if s.startsWith("Feed daemon active"): daemonSeen = true
  check daemonSeen, "Status nennt den Daemon: " & $sources
finally:
  w.stopPoller()
  discard stopDaemon(daemon)
  sleep(500)
  try: removeDir(root)
  except OSError: discard
if failures == 0: echo "all ok" else: quit(1)
