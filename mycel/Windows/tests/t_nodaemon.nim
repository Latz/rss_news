## `feedDaemon = never`: Myzel ruft die Feeds selbst ab (ueber feedcore), der Daemon wird nicht angesprochen.
## Aufruf: nim c -r tests/t_nodaemon.nim
import std/[os, strutils, tables]
import testserver
import ../[config, graph, poller]
import pollerenv

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

let root = getTempDir() / "myzel_nodaemon_test_" & $getCurrentProcessId()
var routes = defaultRoutes()
routes["/a.rss"] = Route(status: 200, body: freshRss("a"), contentType: "application/rss+xml")
let port = startServer(routes)
let urlA = "http://127.0.0.1:" & $port & "/a.rss"
setupApp(root / "appdata", urlA)
putEnv("FEEDDAEMON_PIPE", r"\\.\pipe\MyzelNoDaemon" & $getCurrentProcessId())   # es gibt dort keinen Daemon

var w: Poller
try:
  w.startPoller(dbPath(), 15, 7, defaultParams(), daemonNever = true)
  var sources: seq[string]
  check waitFor(w, 30, sources, proc(): bool = articleCount() >= 2), "eigener Abruf speichert die Artikel"
  check articleCount() == 2, "genau zwei Artikel"
  check hits("/a.rss") == 1, "ein Abruf"
  discard waitFor(w, 3, sources, proc(): bool = false)
  var own = false
  for s in sources:
    if not s.toLowerAscii.contains("daemon active"): own = true
  check own, "Status nennt den eigenen Abruf: " & $sources
finally:
  w.stopPoller()
  sleep(300)
  try: removeDir(root)
  except OSError: discard
if failures == 0: echo "all ok" else: quit(1)
